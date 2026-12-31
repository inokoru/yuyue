import SwiftUI
import AVFoundation

#if os(macOS)
/// 设置 · 朗读: first where the voices come from, a row
/// for this Mac and each cloud; one opened, its voices as voice messages that each say the line
/// you sent. Clicking only plays; 选择 (on hover, or in the right column) makes it read that kind
/// of book. The one reading is pinned at the top.
struct ListeningPage: View {
    let library: Library
    @AppStorage("player.rate") private var rate = 1.0
    private var focus: ListeningFocus { .shared }

    var body: some View {
        let _ = focus.tick
        Group {
            if let source = focus.source {
                VoiceSourcePage(source: source)
            } else if focus.highlightOpen {
                highlightSubpage
            } else {
                sources
            }
        }
        .sheet(
            isPresented: Binding(get: { focus.addingSheet }, set: { focus.addingSheet = $0 }),
            onDismiss: { focus.addingProvider = nil }
        ) {
            VoiceProviderSheet(initial: focus.addingProvider) { added in
                focus.reload()
                focus.page = nil
                withAnimation(YYMotion.standard) {
                    focus.open(.cloud(added))
                }
            }
            .buttonStyle(.automatic)
            .paperWindow()
        }
        .onReceive(NotificationCenter.default.publisher(for: KokoroModel.ready)) { _ in focus.tick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: NeuTtsModel.ready)) { _ in focus.tick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: PokkaModel.ready)) { _ in focus.tick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: MiliModel.ready)) { _ in focus.tick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: LiveVoiceModel.ready)) { _ in focus.tick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: CohereListener.ready)) { _ in
            CohereDownload.shared.refresh()
            focus.tick &+= 1
        }
        .onAppear {
            SystemVoice.watch()
            focus.reload()
            #if DEBUG
            // `-debugCloudVoice openai|azure|elevenlabs|xiaomi|…` opens that one (right column if set up,
            // or in the add sheet if not); `-debugVoiceSource mac|openai|…` opens its voices;
            // `-debugVoiceMacPanel 1` this Mac's panel. Once, or ‹ could never leave.
            if !focus.debugApplied {
                focus.debugApplied = true
                if let d = UserDefaults.standard.string(forKey: "debugCloudVoice") {
                    if d == "add" {
                        focus.addingProvider = nil
                        focus.addingSheet = true
                    } else if let p = CloudVoice.Provider(rawValue: d) {
                        if p.isSetUp {
                            focus.page = p
                        } else {
                            focus.addingProvider = p
                            focus.addingSheet = true
                        }
                    }
                }
                if let d = UserDefaults.standard.string(forKey: "debugVoiceSource") { focus.source = VoiceSource(rawValue: d) }
                if UserDefaults.standard.bool(forKey: "debugVoiceMacPanel") { focus.macPanel = true }
            }
            #endif
        }
    }

    private var sources: some View {
        let shown = VoiceSource.active()
        let activeReads: [(VoiceBook, VoiceSource, any Voice)] = VoiceBook.displayedReads.compactMap { b in
            b.current.map { (b, VoiceSource.of($0), $0) }
        }
        return VStack(alignment: .leading, spacing: 12) {
            SettingsHeading(String(localized: "声音来源"), note: String(localized: "选择声音来源以试听音色"))
                .padding(.bottom, -2)
            FlatCard {
                ForEach(Array(shown.enumerated()), id: \.element) { i, s in
                    if i > 0 { Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.leading, 53).padding(.trailing, 9) }
                    SourceRow(
                        source: s,
                        reads: activeReads.compactMap { $0.1 == s ? ($0.0, $0.2) : nil }
                    )
                }
                Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.leading, 53).padding(.trailing, 9)
                AddVoiceSourceRow {
                    focus.addingProvider = nil
                    focus.addingSheet = true
                }
                .settingsAnchor(.listeningAddSource)
            }
            .settingsAnchor(.listeningSources, card: true)
            SettingsNote(String(localized: "下载「米粒」、「Pokka」、「NeuTTS」或「Kokoro」离线语音可跨端断网使用，也可直接使用系统自带语音或免密钥的「百度在线语音」。"))
            SettingsHeading(String(localized: "语速"), note: String(localized: "读书窗口里调的也是这一个"))
            FlatCard {
                HStack(spacing: 8) {
                    Text("慢").font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                    Slider(value: Binding(get: { min(3.0, max(0.8, rate == 0 ? 1 : rate)) }, set: { rate = ($0 * 10).rounded() / 10 }), in: 0.8 ... 3.0)
                        .frame(width: 150)
                        .tint(YYColor.t1)
                    Text("快").font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                    rateMenu
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 9)
                .frame(height: 40)
            }
            .settingsAnchor(.listeningRate, card: true)
            SettingsHeading(String(localized: "朗读高亮"), note: String(localized: "切换文字变色、底色高亮、流光扫读、聚光专注或墨线"))
            FlatCard {
                ReadHighlightSettingsRow(library: library, macCardStyle: true) {
                    withAnimation(YYMotion.standard) { focus.openHighlight() }
                }
            }
            .settingsAnchor(.listeningHighlight, card: true)
            MacAsrSettingsSection()
            Spacer(minLength: 0)
        }
    }

    private var highlightSubpage: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                SquareBackButton(help: String(localized: "回到朗读")) {
                    withAnimation(YYMotion.standard) { focus.close() }
                }
                Text("朗读高亮")
                    .font(.yy(size: 14, weight: .bold))
                    .foregroundStyle(YYColor.t1)
                Spacer(minLength: 8)
            }
            FlatCard {
                ReadHighlightSettingsCard(library: library)
            }
            SettingsNote(String(localized: "默认使用「文字变色」，干净无下划线；所有样式与颜色都会自动适配日间与夜间纸色，在读书窗口的「听书」或「更多」中也能随时切换。"))
            Spacer(minLength: 0)
        }
    }

    /// Tactile playback speed popover matching all macOS players.
    private var rateMenu: some View {
        let current = rate == 0 ? 1 : rate
        return YYSpeedMenu(rate: current) { next in
            rate = next
        } label: {
            YYPaperPickerLabel(
                title: YYPlaybackRate.label(current),
                compact: true,
                monospacedDigits: true,
                showChevrons: false
            )
        }
        .padding(.leading, 6)
    }
}

#endif

/// A path in an SVG's own numbers, scaled to the frame's width: the marks drawn for this page.
nonisolated struct SVGShape: Shape {
    let d: String
    var box: CGFloat = 16

    private static let cache = Mutex<[String: Path]>([:])

    func path(in rect: CGRect) -> Path {
        let k = rect.width / box
        return Self.cachedPath(d).applying(CGAffineTransform(scaleX: k, y: k).translatedBy(x: rect.minX / k, y: rect.minY / k))
    }

    private static func cachedPath(_ d: String) -> Path {
        if let hit = cache.withLock({ $0[d] }) { return hit }
        let built = parse(d)
        cache.withLock { $0[d] = built }
        return built
    }

    /// M L H V C Z, either case, numbers run together as SVGs write them.
    private static func parse(_ d: String) -> Path {
        var path = Path()
        var at = CGPoint.zero, start = CGPoint.zero
        let chars = Array(d)
        var i = 0
        var cmd: Character = "M"
        func number() -> CGFloat {
            while i < chars.count, chars[i] == " " || chars[i] == "," { i += 1 }
            let from = i
            if i < chars.count, chars[i] == "-" { i += 1 }
            var dot = false
            while i < chars.count, chars[i].isNumber || (chars[i] == "." && !dot) {
                if chars[i] == "." { dot = true }
                i += 1
            }
            return CGFloat(Double(String(chars[from ..< i])) ?? 0)
        }
        while true {
            while i < chars.count, chars[i] == " " || chars[i] == "," { i += 1 }
            guard i < chars.count else { break }
            if chars[i].isLetter { cmd = chars[i]; i += 1 }
            let rel = cmd.isLowercase
            let base = rel ? at : .zero
            switch cmd.uppercased() {
            case "M":
                let x = number(), y = number()
                at = CGPoint(x: base.x + x, y: base.y + y)
                start = at
                path.move(to: at)
                cmd = rel ? "l" : "L"
            case "L":
                let x = number(), y = number()
                at = CGPoint(x: base.x + x, y: base.y + y)
                path.addLine(to: at)
            case "H":
                at.x = base.x + number()
                path.addLine(to: at)
            case "V":
                at.y = base.y + number()
                path.addLine(to: at)
            case "C":
                let x1 = number(), y1 = number(), x2 = number(), y2 = number(), x = number(), y = number()
                let end = CGPoint(x: base.x + x, y: base.y + y)
                path.addCurve(to: end, control1: CGPoint(x: base.x + x1, y: base.y + y1), control2: CGPoint(x: base.x + x2, y: base.y + y2))
                at = end
            default:
                path.closeSubpath()
                at = start
            }
        }
        return path
    }
}

/// The marks of this page.
enum VoiceGlyph {
    static let pin = "M9.6 1.9l4.5 4.5-1.2.5-2.7 2.7.4 3.1-1.1 1.1-2.9-2.9-3.7 3.7-.7-.7 3.7-3.7L3 7.3l1.1-1.1 3.1.4 2.7-2.7z"
    static let pinHead = "M9.6 1.9l4.5 4.5-1.2.5-2.7 2.7.4 3.1-1.1 1.1-6.8-6.8L4.8 6l3.1.4 2.7-2.7z"
    static let pinStem = "M5.6 10.4l-3.3 3.3"
    static let quote = "M3.2 9.6c0-2.6 1.4-4.5 3.6-5.4l.5 1c-1.2.6-1.9 1.5-2 2.7h1.9v3.6H3.2zm5.6 0c0-2.6 1.4-4.5 3.6-5.4l.5 1c-1.2.6-1.9 1.5-2 2.7h1.9v3.6H8.8z"
    static let play = "M2.8 1.4v7.2l6-3.6z"
    static let playLarge = "M2.5 1.2v7.6l6.3-3.8z"
    static let pause = "M2 1.5h2.2v7H2zM5.8 1.5H8v7H5.8z"
    static let tick = "M2 6.5l2.6 2.5L10 3.2"
    static let send = "M6 10V2M2.5 5.5L6 2l3.5 3.5"
    static let back = "M6 2L2 6l4 4"
    static let chevron = "M2 2l4 4-4 4"
}

/// The little pin; `head`: the badge's, with its stem drawn apart.
private struct PinGlyph: View {
    let size: CGFloat
    var badge = false

    var body: some View {
        ZStack {
            if badge {
                SVGShape(d: VoiceGlyph.pinHead).fill()
                SVGShape(d: VoiceGlyph.pinStem).stroke(style: StrokeStyle(lineWidth: 1.3 * size / 16, lineCap: .round))
            } else {
                SVGShape(d: VoiceGlyph.pin).fill()
            }
        }
        .frame(width: size, height: size)
    }
}

/// ▶ / ❚❚ in a box of ten.
private struct PlayGlyph: View {
    let playing: Bool
    let size: CGFloat
    var large = false

    var body: some View {
        SVGShape(d: playing ? VoiceGlyph.pause : large ? VoiceGlyph.playLarge : VoiceGlyph.play, box: 10)
            .fill()
            .frame(width: size, height: size)
    }
}

/// A CSS shadow with a negative spread: narrower than what casts it, so it shows only below.
/// `.shadow` can't do that; it glows on every side.
extension View {
    /// A hairline outside the edge, as `box-shadow: 0 0 0 .5px` draws it: strokeBorder would take
    /// half a point off everything it goes round.
    func ring(_ color: Color, radius: CGFloat) -> some View {
        overlay(RoundedRectangle(cornerRadius: radius).inset(by: -0.25).stroke(color, lineWidth: 0.5).allowsHitTesting(false))
    }

    func spreadShadow(_ color: Color, y: CGFloat, blur: CGFloat, spread: CGFloat, radius: CGFloat) -> some View {
        background {
            RoundedRectangle(cornerRadius: max(0, radius - spread)).fill(color)
                .padding(spread).offset(y: y).blur(radius: blur / 2)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Where voices come from

/// This Mac, or one of the clouds.

enum VoiceSource: Hashable {
    case mili
    case pokka
    case neutts
    case kokoro
    case mac
    case cloud(CloudVoice.Provider)

    var isLocalEngine: Bool {
        switch self {
        case .mili, .pokka, .neutts, .kokoro, .mac: true
        case .cloud: false
        }
    }

    static var all: [VoiceSource] {
        var offline: [VoiceSource] = [.mili]
        if !PokkaModel.deviceUnsupported { offline.append(.pokka) }
        if !NeuTtsModel.deviceUnsupported { offline.append(.neutts) }
        offline.append(.kokoro)
        return offline + CloudVoice.Provider.allCases.map { .cloud($0) } + [.mac]
    }

    static func active() -> [VoiceSource] {
        var offline: [VoiceSource] = [.mili]
        if !PokkaModel.deviceUnsupported { offline.append(.pokka) }
        if !NeuTtsModel.deviceUnsupported { offline.append(.neutts) }
        offline.append(.kokoro)
        return offline
            + CloudVoice.Provider.allCases
                .filter(\.isSetUp)
                .map { .cloud($0) }
            + [.mac]
    }

    init?(rawValue: String) {
        switch rawValue {
        case "mili": self = .mili
        case "pokka": self = .pokka
        case "neutts": self = .neutts
        case "neural", "kokoro": self = .kokoro
        case "mac", "system": self = .mac
        default:
            if let p = CloudVoice.Provider(rawValue: rawValue) { self = .cloud(p) } else { return nil }
        }
    }

    var title: String {
        switch self {
        case .mili: String(localized: "米粒离线语音")
        case .pokka: String(localized: "Pokka 离线语音")
        case .neutts: String(localized: "NeuTTS 离线语音")
        case .kokoro: String(localized: "Kokoro 离线语音")
        case .mac: String(localized: "\(SettingsDevice.name) · 系统语音")
        case .cloud(let p): p.title
        }
    }

    /// 顶部紧凑标签页短名，避免在中间栏挤压截断；悬停 tooltip 仍展示完整 `title`。
    var tabTitle: String {
        switch self {
        case .mili: String(localized: "米粒离线")
        case .pokka: String(localized: "Pokka 离线")
        case .neutts: String(localized: "NeuTTS 离线")
        case .kokoro: String(localized: "Kokoro 离线")
        case .mac: String(localized: "系统语音")
        case .cloud(let p): p.tabTitle
        }
    }

    var tabHelp: String {
        switch self {
        case .mili, .pokka, .neutts, .kokoro, .mac: String(localized: "\(title) · 本机离线")
        case .cloud(let p):
            if let badge = p.badge { "\(p.title) · \(badge)" } else { p.title }
        }
    }

    var settingsLabel: String {
        switch self {
        case .mili: String(localized: "米粒离线语音设置与下载")
        case .pokka: String(localized: "Pokka 离线语音设置与下载")
        case .neutts: String(localized: "NeuTTS 离线语音设置与下载")
        case .kokoro: String(localized: "Kokoro 离线语音设置与下载")
        case .mac: String(localized: "系统语音说明")
        case .cloud(let p) where p.isFreeOnline: String(localized: "\(p.title)设置")
        case .cloud(let p) where p.isLocal: String(localized: "\(p.title)连接与地址")
        case .cloud(let p): String(localized: "\(p.title) 的 Key 和连接")
        }
    }

    var isSetUp: Bool {
        switch self {
        case .mili: true
        case .pokka: !PokkaModel.deviceUnsupported
        case .neutts: !NeuTtsModel.deviceUnsupported
        case .kokoro, .mac: true
        case .cloud(let p): p.isSetUp
        }
    }

    var mark: ServiceTile.Mark {
        switch self {
        case .mili: .mili
        case .pokka: .pokka
        case .neutts: .neutts
        case .kokoro: .kokoro
        #if os(macOS)
        case .mac: .laptop
        #else
        case .mac: .phone
        #endif
        case .cloud(let p): .cloud(p)
        }
    }

    /// Its voices that read `tag`.
    func voices(for tag: String) -> [any Voice] {
        switch self {
        case .mili:
            return MiliModel.supportsLanguage(tag) ? MiliModel.builtinVoices(for: tag) : []
        case .pokka:
            var out: [any Voice] = []
            if !PokkaModel.deviceUnsupported, PokkaModel.supportsLanguage(tag) {
                let tier = PokkaModel.activeTier ?? (PokkaModel.standardSupported ? .standard : .mini)
                out += PokkaModel.builtinVoices(for: tag, tier: tier)
            }
            for entry in ClonedVoices.entries() where ClonedVoices.hasLocalPokkaVoice(entry.id) {
                if let v = ClonedVoices.resolvePokkaVoice(entry.id), v.speaks(tag) {
                    out.append(v)
                }
            }
            return Voices.unique(out)
        case .neutts:
            var out: [any Voice] = []
            if !NeuTtsModel.deviceUnsupported, NeuTtsModel.supportsLanguage(tag) {
                out += NeuTtsModel.builtinVoices(for: tag)
            }
            for entry in ClonedVoices.entries() where entry.isPlayable {
                if let v = ClonedVoices.resolveNeuTtsVoice(entry.id), v.speaks(tag) {
                    out.append(v)
                }
            }
            return Voices.unique(out)
        case .kokoro:
            var out: [any Voice] = []
            if !KokoroModel.deviceUnsupported, CardVoice.supportsLanguage(tag) {
                out += KokoroModel.builtinVoices(for: tag)
            }
            for entry in ClonedVoices.entries() where entry.isPlayable {
                if let v = ClonedVoices.resolveVoice(entry.id), !(v is PokkaClonedVoice), !(v is NeuTtsClonedVoice), !(v is ClonedVoice), v.speaks(tag) {
                    out.append(v)
                }
            }
            return Voices.unique(out)
        case .mac:
            return SystemVoice.all(for: tag)
        case .cloud(let p):
            return Voices.unique(CloudVoice.all().filter { $0.provider == p && $0.speaks(tag) })
        }
    }

    var voiceCount: Int {
        switch self {
        case .mili:
            return MiliModel.allSpeakers().count
        case .pokka:
            var ids = Set<String>()
            if !PokkaModel.deviceUnsupported {
                let tier = PokkaModel.activeTier ?? (PokkaModel.standardSupported ? .standard : .mini)
                ids.formUnion(PokkaModel.allSpeakers(tier: tier).map(\.id))
            }
            ids.formUnion(ClonedVoices.entries().filter { ClonedVoices.hasLocalPokkaVoice($0.id) }.map(\.id))
            return ids.count
        case .neutts:
            var ids = Set<String>()
            if !NeuTtsModel.deviceUnsupported {
                ids.formUnion(NeuTtsModel.allSpeakers().map(\.id))
            }
            ids.formUnion(ClonedVoices.entries().filter { $0.isPlayable && ClonedVoices.hasLocalNeuTtsVoice($0.id) }.map(\.id))
            return ids.count
        case .kokoro:
            var ids = Set<String>()
            if KokoroModel.isInstalled {
                ids.formUnion(KokoroModel.builtinVoices(for: "zh").map(\.id))
                ids.formUnion(KokoroModel.builtinVoices(for: "en").map(\.id))
            } else {
                ids.formUnion(KokoroModel.fallbackSpeakers.map(\.id))
            }
            return ids.count
        case .mac:
            return SystemVoice.all().count
        case .cloud(let p):
            return p.voiceCount
        }
    }

    static func of(_ voice: any Voice) -> VoiceSource {
        if voice is MiliVoice { return .mili }
        if voice is PokkaVoice || voice is PokkaClonedVoice { return .pokka }
        if voice is NeuTtsVoice || voice is NeuTtsClonedVoice { return .neutts }
        if let c = voice as? CloudVoice { return .cloud(c.provider) }
        if let cl = voice as? ClonedVoice, cl.isReady { return .cloud(.elevenlabs) }
        if voice is SystemVoice { return .mac }
        return .kokoro
    }
}

/// Languages a book voice preference can be configured for.
enum VoiceBook: String, CaseIterable, Identifiable {
    case zh, en, ja, fr, ko, de, es, it, pt, ru

    static let pinned: [VoiceBook] = [.zh, .en, .ja, .fr]
    static let extra: [VoiceBook] = [.ko, .de, .es, .it, .pt, .ru]
    static let enabledExtraKey = "voice.picker.extraLanguages"

    static var enabledExtras: [VoiceBook] {
        let raw = UserDefaults.standard.stringArray(forKey: enabledExtraKey) ?? []
        var out = raw.compactMap(VoiceBook.init(rawValue:)).filter { !pinned.contains($0) }
        for b in extra where !out.contains(b) {
            if let v = UserDefaults.standard.string(forKey: b.key), !v.isEmpty {
                out.append(b)
            }
        }
        return out
    }

    static func enableExtra(_ book: VoiceBook) {
        guard !pinned.contains(book) else { return }
        var list = UserDefaults.standard.stringArray(forKey: enabledExtraKey) ?? []
        if !list.contains(book.rawValue) {
            list.append(book.rawValue)
            UserDefaults.standard.set(list, forKey: enabledExtraKey)
        }
    }

    /// Core book languages (`zh`, `en`) plus any other language with an explicit saved preference.
    static var displayedReads: [VoiceBook] {
        [.zh, .en] + allCases.filter { $0 != .zh && $0 != .en && !(UserDefaults.standard.string(forKey: $0.key) ?? "").isEmpty }
    }

    /// Default tab matching the effective app UI language (respecting any `AppLanguage` override and system preference).
    static var defaultForUI: VoiceBook {
        switch AppLanguage.chosen {
        case .zh, .zhHant:
            return .zh
        case .en:
            return .en
        case .system:
            let effective = UserDefaults.standard.stringArray(forKey: "AppleLanguages")?.first
                ?? Locale.preferredLanguages.first
                ?? Bundle.main.preferredLocalizations.first
            if let effective {
                return effective.lowercased().hasPrefix("zh") ? .zh : .en
            }
            return AppLanguage.running == .en ? .en : .zh
        }
    }

    var id: String { rawValue }
    var key: String { "player.voice." + rawValue }
    var title: String {
        switch self {
        case .zh: String(localized: "中文书")
        case .en: String(localized: "英文书")
        case .ja: String(localized: "日文书")
        case .fr: String(localized: "法文书")
        case .ko: String(localized: "韩文书")
        case .de: String(localized: "德文书")
        case .es: String(localized: "西文书")
        case .it: String(localized: "意文书")
        case .pt: String(localized: "葡文书")
        case .ru: String(localized: "俄文书")
        }
    }
    var line: String { DailyQuote.shared.current(rawValue).text }

    /// The voice reading it: the one chosen, or Kokoro/Live narrator, or keyless online voice, or system fallback.
    var current: (any Voice)? {
        let id = UserDefaults.standard.string(forKey: key) ?? ""
        if !id.isEmpty, let v = Voices.find(id), v.speaks(rawValue) { return v }
        if let def = MiliModel.defaultNarrator(for: rawValue) { return def }
        if let def = NeuTtsModel.defaultNarrator(for: rawValue) { return def }
        if KokoroModel.isInstalled, let def = KokoroModel.defaultNarrator(for: rawValue) { return def }
        if CloudVoice.Provider.free.isSetUp,
           let free = CloudVoice.all().first(where: { $0.provider == .free && $0.speaks(rawValue) }) {
            return free
        }
        return SystemVoice.best(for: rawValue)
    }

    func choose(_ voice: any Voice) {
        Player.saveVoicePreference(voice.id, for: rawValue)
    }

    /// Lines to try a voice on, for the “ at the start of the box.
    var quickLines: [(name: String, line: String)] {
        guard self == .zh || self == .en else { return [] }
        return self == .zh
            ? [(String(localized: "对话"), "“这是谁？”我问。“这是闰土呀，你忘了么？”"),
               (String(localized: "数字"), "第 12 章，1986 年 3 月 4 日，下午 3:40。"), (String(localized: "中英夹杂"), "Hello，今天读到 Chapter 3 了。")]
            : [("Dialogue", "\"Is it you?\" she asked. \"Of course it is,\" he said."), ("Numbers", "Chapter 12, page 304: the year was 1859.")]
    }

    /// Put in the box for you to change, not sent.
    var bookLine: (hint: String, line: String) {
        self == .zh ? ("从《故乡》里随手取一句", "时候既然是深冬；渐近故乡时，天气又阴晦了。")
            : ("A line from Pride and Prejudice", "It is a truth universally acknowledged.")
    }
}

/// White, a hairline, no shadow.
private struct FlatCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(3)
            .background(YYColor.card, in: .rect(cornerRadius: 12))
            .ring(YYColor.line, radius: 12)
    }
}

/// A row of 声音来源: its tile, name, how many voices; which books it reads at the end.
private struct SourceRow: View {
    let source: VoiceSource
    let reads: [(VoiceBook, any Voice)]
    @State private var hovering = false
    private var focus: ListeningFocus { .shared }

    var body: some View {
        let _ = SettingsLog.shared.entries
        let on = source.isSetUp
        let localOffline: Bool = {
            if case .cloud(let p) = source, p.isLocal, on {
                return LocalVoiceProbe.shared.wasChecked(p) && !LocalVoiceProbe.shared.isLive(p)
            }
            return false
        }()
        let selected = focus.isShowingConfig(for: source)
        let openRow = {
            if on && !localOffline {
                focus.page = nil
                focus.macPanel = false
                focus.macPanelSource = nil
                focus.open(source)
            } else if case .cloud(let p) = source {
                focus.macPanel = false
                focus.macPanelSource = nil
                focus.page = p
            }
        }
        HStack(spacing: 4) {
            Button(action: openRow) {
                HStack(spacing: 12) {
                    ServiceTile(mark: source.mark, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(source.title).font(.yy(size: 13, weight: .medium)).foregroundStyle(YYColor.t1)
                            switch source {
                            case .mili, .pokka, .neutts, .kokoro, .mac:
                                Text("本机离线")
                                    .font(.yy(size: 10, weight: .semibold))
                                    .foregroundStyle(YYColor.t2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(YYColor.t1.opacity(0.07), in: .capsule)
                            case .cloud(let p) where p.isFreeOnline:
                                Text("免密钥")
                                    .font(.yy(size: 10, weight: .semibold))
                                    .foregroundStyle(YYColor.ok)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(YYColor.ok.opacity(0.11), in: .capsule)
                            case .cloud(let p) where p.isLocal && on:
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(localOffline ? YYColor.warn : YYColor.ok)
                                        .frame(width: 5.5, height: 5.5)
                                    Text(localOffline ? String(localized: "服务未启动") : (p.isAutoDiscovered && !UserDefaults.standard.bool(forKey: p.enabledName) ? String(localized: "本机自动发现") : String(localized: "本机运行中")))
                                        .font(.yy(size: 10, weight: .medium))
                                        .foregroundStyle(localOffline ? YYColor.warn : YYColor.ok)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background((localOffline ? YYColor.warn : YYColor.ok).opacity(0.1), in: .capsule)
                            default:
                                EmptyView()
                            }
                        }
                        Group {
                            switch source {
                            case .mili:
                                if MiliModel.isInstalled {
                                    Text("已下载 · 中英双语 \(source.voiceCount) 个音色 · 离线可用")
                                } else if case .downloading(let frac) = MiliDownload.shared.phase {
                                    Text("正在下载米粒离线语音 \(Int((frac * 100).rounded()))% · 免费免联网")
                                } else {
                                    Text("中英双语 \(source.voiceCount) 个音色（约 \(MiliModel.totalMegabytesLabel)）· 含多音字与停顿模型")
                                }
                            case .pokka:
                                if let active = PokkaModel.activeTier {
                                    let clones = ClonedVoices.entries().filter { ClonedVoices.hasLocalPokkaVoice($0.id) }.count
                                    let tierLabel = active == .standard
                                        ? String(localized: "标准版 25 语")
                                        : String(localized: "精简版 15 语")
                                    if clones > 0 {
                                        Text("\(source.voiceCount) 个音色 · \(tierLabel) · 本地克隆 \(clones) 个")
                                    } else {
                                        Text("\(source.voiceCount) 个音色 · \(tierLabel) · 支持本地克隆")
                                    }
                                } else if case .downloading(let frac) = PokkaDownload.shared.phase {
                                    Text("正在下载 Pokka 离线语音 \(Int((frac * 100).rounded()))% · 免费免联网")
                                } else {
                                    Text("15 语 30 音色（约 \(PokkaModel.miniMegabytes) MB）· 可选标准版 25 语含粤语 · 支持本地克隆")
                                }
                            case .neutts:
                                if NeuTtsModel.isInstalled {
                                    let clones = ClonedVoices.entries().filter { ClonedVoices.hasLocalNeuTtsVoice($0.id) }.count
                                    if clones > 0 {
                                        Text("\(source.voiceCount) 个 9 语自然音色 · 本地克隆 \(clones) 个 · 免费免联网")
                                    } else {
                                        Text("\(source.voiceCount) 个 9 语自然音色 · 超低延迟流式 · 支持本地克隆")
                                    }
                                } else if case .downloading(let frac) = NeuTtsDownload.shared.phase {
                                    Text("正在下载 NeuTTS 离线语音 \(Int((frac * 100).rounded()))% · 免费免联网")
                                } else if !NeuTtsDownload.shared.runtimeAvailable {
                                    Text("9 语 22 音色（约 \(NeuTtsModel.totalMegabytes) MB）· 支持本地克隆 · 待内置原生引擎")
                                } else {
                                    Text("下载离线模型（约 \(NeuTtsModel.totalMegabytes) MB）· 9 语 22 音色 · 支持本地 8 秒克隆")
                                }
                            case .kokoro:
                                if KokoroModel.isInstalled {
                                    Text("\(source.voiceCount) 个中英离线音色 · 跨端轻量离线，无需联网")
                                } else if case .downloading(let frac) = KokoroDownload.shared.phase {
                                    Text("正在下载 Kokoro 离线语音 \(Int((frac * 100).rounded()))% · 免费免联网")
                                } else {
                                    Text("下载离线模型（约 \(KokoroModel.totalMegabytes) MB）· 中英 \(source.voiceCount) 个音色")
                                }
                            case .mac:
                                Text("\(source.voiceCount) 个音色 · 免下载，直接调用系统语音")
                            case .cloud(let p):
                                if !on {
                                    Text(p.blurb)
                                } else if p == .edge {
                                    Text("\(source.voiceCount) 个微软神经音色 · 免密钥直连，已读缓存在本机")
                                } else if p == .free {
                                    Text("\(source.voiceCount) 个中英音色 · 免注册开箱即听，已读缓存在本机")
                                } else if p.isLocal {
                                    Text(localOffline ? String(localized: "打开 \(p.title) 后即可使用 · \(p.savedURL)") : String(localized: "\(source.voiceCount) 个音色 · 本地免费免联网"))
                                } else {
                                    Text(String(localized: "\(source.voiceCount) 个音色 · 已连接"))
                                }
                            }
                        }
                        .font(.yy(size: 11)).foregroundStyle(YYColor.t3).lineLimit(1)
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 8)
                    if !reads.isEmpty {
                        let visible = Array(reads.prefix(2))
                        let overflow = reads.count - visible.count
                        let allTooltip = reads.map { "\($0.0.title) · \($0.1.name)" }.joined(separator: "\n")
                        VStack(alignment: .trailing, spacing: 2) {
                            ForEach(Array(visible.enumerated()), id: \.element.0) { idx, item in
                                HStack(spacing: 4) {
                                    Label("\(item.0.title) · \(item.1.name)", systemImage: "pin.fill")
                                        .labelStyle(PinLabelStyle())
                                        .font(.yy(size: 11)).foregroundStyle(YYColor.t2).lineLimit(1)
                                    if idx == 1 && overflow > 0 {
                                        Text("+\(overflow)")
                                            .font(.yy(size: 9.5, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(YYColor.t2)
                                            .padding(.horizontal, 4.5)
                                            .padding(.vertical, 1)
                                            .background(YYColor.t1.opacity(0.07), in: .capsule)
                                            .fixedSize()
                                    }
                                }
                                .frame(maxWidth: 168, alignment: .trailing)
                            }
                        }
                        .help(overflow > 0 ? allTooltip : "")
                    }
                    if !on {
                        Text("待配置").font(.yy(size: 11.5)).foregroundStyle(YYColor.t3).fixedSize()
                    }
                }
                .padding(.leading, 10)
                .padding(.vertical, 8)
                .frame(minHeight: 58)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if on {
                Button {
                    withAnimation(YYMotion.quick) {
                        focus.toggleConfig(for: source)
                    }
                } label: {
                    Image(systemName: "gearshape")
                        .font(.yy(size: 12.5, weight: .medium))
                        .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(selected ? YYColor.card : .clear)
                                .shadow(color: selected ? .black.opacity(0.08) : .clear, radius: 1, y: 1)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(selected ? YYColor.line : .clear, lineWidth: 0.5)
                        )
                        .contentShape(.rect)
                }
                .buttonStyle(HoverSquareStyle(on: false))
                .opacity(hovering || selected ? 1 : 0)
                .allowsHitTesting(hovering || selected)
                .help(source.settingsLabel)
                .accessibilityLabel(source.settingsLabel)
            }

            Button(action: openRow) {
                SVGShape(d: VoiceGlyph.chevron, box: 8)
                    .stroke(YYColor.t3, style: StrokeStyle(lineWidth: 1.6 * 7 / 8, lineCap: .round, lineJoin: .round))
                    .frame(width: 7, height: 11)
                    .padding(.leading, 2)
                    .padding(.trailing, 12)
                    .frame(minHeight: 58)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .background(selected ? YYColor.t1.opacity(0.055) : hovering ? YYColor.t1.opacity(0.035) : .clear, in: .rect(cornerRadius: 9))
        .onHover { hovering = $0 }
        .animation(YYMotion.quick, value: hovering)
        .contextMenu {
            if on {
                Button {
                    withAnimation(YYMotion.quick) {
                        focus.toggleConfig(for: source)
                    }
                } label: {
                    Label("配置", systemImage: "gearshape")
                }
            }
        }
    }
}

/// ＋ 添加声音来源 row at the foot of 声音来源 card, matching 书伴's 添加服务商.
private struct AddVoiceSourceRow: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ServiceTile(mark: .add, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text("添加声音来源").font(.yy(size: 13, weight: .medium)).foregroundStyle(YYColor.t2)
                    Text("火山豆包、Fish Audio、小米 MiMo（限时免费）、硅基流动、本机 VoiceStudio…")
                        .font(.yy(size: 11)).foregroundStyle(YYColor.t3).lineLimit(1)
                }
                Spacer(minLength: 8)
                SVGShape(d: VoiceGlyph.chevron, box: 8)
                    .stroke(YYColor.t3, style: StrokeStyle(lineWidth: 1.6 * 7 / 8, lineCap: .round, lineJoin: .round))
                    .frame(width: 7, height: 11)
            }
            .padding(.leading, 10).padding(.trailing, 12)
            .frame(height: 56)
            .background(hovering ? YYColor.t1.opacity(0.035) : .clear, in: .rect(cornerRadius: 9))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A small pin before the words, tighter than a Label's own.
struct PinLabelStyle: LabelStyle {
    var size: CGFloat = 9

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            PinGlyph(size: size)
            configuration.title
        }
    }
}

// MARK: - One source's voices

/// ‹, the sources as tabs, ⚙ (its key in the right column); 中文书 / 英文书; the one reading, pinned;
/// then your line and every other voice as voice messages, which alone scroll; the box to send
/// them another line.
struct VoiceSourcePage: View {
    let source: VoiceSource
    @State private var scrolled = false
    @State private var keyboardScrollID: String?
    @State private var linesOpen = false
    @State private var draft = ""
    @State private var cloneDetailID: String?
    @State private var cloneRefresh = 0
    @State private var fishSearchText = ""
    @State private var fishActiveQuery: String?
    @State private var fishSearchResults: [CloudVoice] = []
    @State private var fishSearchPage = 0
    @State private var fishSearchTotal = 0
    @State private var fishSearchHasMore = false
    @State private var fishSearching = false
    @State private var fishSearchError: String?
    @State private var fishLoadingMore = false
    @State private var fishLoadMoreError: String?
    @State private var fishAddOpen = false
    @State private var fishRefInput = ""
    @State private var fishRefName = ""
    @State private var fishAddingRef = false
    @State private var fishAddError: String?
    @State private var fishAddStatus: String?
    @FocusState private var typing: Bool
    private var focus: ListeningFocus { .shared }

    private var fishProvider: CloudVoice.Provider? {
        if case .cloud(let p) = source, CloudVoice.isFishProvider(p) { return p }
        return nil
    }

    var body: some View {
        let _ = focus.tick
        let _ = cloneRefresh
        // ⌘Z or 最近改过 can change who's reading from outside this page.
        let _ = SettingsLog.shared.entries
        let book = focus.book
        let current = book.current
        let voices = source.voices(for: book.rawValue).filter { $0.id != current?.id }
        let groups = VoiceGroup.groups(voices, source: source)
        VStack(alignment: .leading, spacing: 0) {
            // iPhone: ‹, the name and ⚙ are its navigation bar's.
            #if os(macOS)
            HStack(spacing: 8) {
                SquareBackButton(help: String(localized: "回到声音来源")) { focus.close() }
                SourceTabs(selection: source)
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    offlineDownloadButton
                    gear
                }
            }
            #endif
            HStack(spacing: 8) {
                BookSegments(selection: book) { scrolled = false; focus.selectBook($0) }
                Spacer(minLength: 8)
                #if os(macOS)
                if let current {
                    PinnedVoiceMini(
                        voice: current,
                        book: book,
                        elsewhere: VoiceSource.of(current) != source
                    )
                } else {
                    Text("点击试听，悬停后点击「选择」")
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                #else
                if source == .neutts || source == .pokka {
                    CloneVoicePillButton()
                } else {
                    Text("轻点试听，满意后轻点「选择」").font(.yy(size: 11)).foregroundStyle(YYColor.t3).lineLimit(1).minimumScaleFactor(0.8)
                }
                #endif
            }
            .padding(.top, 10).padding(.bottom, 8)
            #if os(iOS)
            if let current {
                PinnedVoice(voice: current, book: book, elsewhere: VoiceSource.of(current) != source)
                    .padding(.bottom, 6)
            }
            #endif
            if source == .mac {
                offlineStatusStrip(String(localized: "直接调用系统自带语音，免下载离线可用"))
            }
            // What they're all saying stays in sight; only the voices under it scroll.
            if let custom = focus.customLine(book) {
                YourLine(text: custom) {
                    focus.clearCustomLine(book)
                }
                .padding(.top, 4).padding(.bottom, 4)
            } else {
                DailyQuoteCard(
                    quote: DailyQuote.shared.current(book.rawValue),
                    refreshing: DailyQuote.shared.refreshing
                ) {
                    focus.clearCustomLine(book)
                    Task { await DailyQuote.shared.refresh(book.rawValue) }
                }
                .padding(.top, 4).padding(.bottom, 4)
            }
            if let fp = fishProvider {
                fishCatalogBar(provider: fp)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: 0).id("voice-picker-top")
                        if let fp = fishProvider, let activeQ = fishActiveQuery {
                            fishSearchSection(provider: fp, query: activeQ, book: book)
                        } else if voices.isEmpty {
                            Text("\(source.title) 没有别的\(book.title)声音了")
                                .font(.yy(size: 11)).foregroundStyle(YYColor.t3).frame(maxWidth: .infinity).padding(.top, 8)
                        } else {
                            ForEach(groups, id: \.title) { g in
                                if source == .mili && g.voices.first?.id.hasPrefix("mili.") == true {
                                    OfflineSectionHeader(source: .mili, title: g.title)
                                } else if source == .pokka && g.voices.first?.id.hasPrefix("pokka.") == true {
                                    OfflineSectionHeader(source: .pokka, title: g.title)
                                } else if source == .neutts && g.voices.first?.id.hasPrefix("neutts.") == true {
                                    OfflineSectionHeader(source: .neutts, title: g.title)
                                } else if source == .kokoro && g.voices.first?.id.hasPrefix("kokoro.") == true {
                                    OfflineSectionHeader(source: .kokoro, title: g.title)
                                } else {
                                    DayLine(title: g.title)
                                }
                                ForEach(g.voices, id: \.id) { v in
                                    VoiceMessage(
                                        voice: v,
                                        book: book,
                                        onDetail: v.id.hasPrefix("cloned.") ? { cloneDetailID = v.id } : nil
                                    )
                                    .id(v.id)
                                }
                            }
                            if let fp = fishProvider {
                                fishPaginationFooter(provider: fp)
                            }
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                    .background(alignment: .top) { YYScrollOffsetAnchor() }
                }
                .yyScrollOffsetContainer()
                .scrollIndicators(.never)
                .yyOnScrollOffsetPast(2) { scrolled = $0 }
                .onChange(of: scrollKey(book)) { _, _ in
                    proxy.scrollTo("voice-picker-top", anchor: .top)
                }
                .onChange(of: source) { _, _ in
                    scrolled = false
                    resetFishState()
                }
                .onChange(of: book) { _, _ in scrolled = false }
                .overlay(alignment: .top) {
                    if scrolled {
                        LinearGradient(colors: [YYColor.bg, YYColor.fade0], startPoint: .top, endPoint: .bottom)
                            .frame(height: 8)
                            .allowsHitTesting(false)
                    }
                }
                .onChange(of: keyboardScrollID) { _, id in
                    if let id {
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) }
                        keyboardScrollID = nil
                    }
                }
                #if os(macOS)
                .overlay(alignment: .bottomTrailing) {
                    if source == .neutts || source == .pokka {
                        CloneVoicePillButton(floating: true)
                            .padding(.trailing, 2)
                            .padding(.bottom, 8)
                    }
                }
                #endif
            }
            VoiceComposer(book: book, draft: $draft, linesOpen: $linesOpen, typing: $typing).padding(.top, 8)
        }
        .overlay {
            if linesOpen {
                Color.clear.contentShape(.rect).onTapGesture { linesOpen = false }
                QuickLines(
                    book: book,
                    useDaily: {
                        let wasDaily = !focus.hasCustomLine(book)
                        linesOpen = false
                        focus.clearCustomLine(book)
                        Task {
                            if wasDaily {
                                await DailyQuote.shared.refresh(book.rawValue)
                            }
                            if let v = book.current {
                                focus.listen(v, text: focus.line(book))
                            }
                        }
                    },
                    send: { linesOpen = false; send($0) },
                    fill: {
                        linesOpen = false
                        draft = $0
                        typing = true
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.bottom, 48)
            }
        }
        #if os(macOS)
        .background(VoiceKeys {
            let list: [any Voice] = fishActiveQuery != nil ? fishSearchResults : groups.flatMap(\.voices)
            return key($0, book: book, order: (current.map { [$0] } ?? []) + list)
        })
        #endif
        .task(id: book) {
            await DailyQuote.shared.ensureToday(book.rawValue) {
                !focus.hasCustomLine(book) && PreviewState.shared.voiceID == nil
            }
        }
        .onAppear {
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "debugVoiceLines") { linesOpen = true }
            // A moment later: the page lays itself out again as it opens, which stops what's playing.
            if UserDefaults.standard.bool(forKey: "debugVoiceListening"), let v = groups.first?.voices.first { focus.listening = v.id }
            // `-debugVoicePick 1`: chooses the next voice, and takes that back 4s later.
            if UserDefaults.standard.bool(forKey: "debugVoicePick"), let v = voices.first {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { focus.pick(v, book: book) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    if let last = SettingsLog.shared.entries.first { SettingsLog.shared.undo(last) }
                    focus.listening = nil
                }
            }
            if let d = UserDefaults.standard.string(forKey: "debugVoiceSend") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { send(d) }
            }
            #endif
        }
        .onDisappear { Voices.stopPreview() }
        .onReceive(NotificationCenter.default.publisher(for: ClonedVoices.changed)) { _ in cloneRefresh &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: KokoroModel.ready)) { _ in cloneRefresh &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: NeuTtsModel.ready)) { _ in cloneRefresh &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: PokkaModel.ready)) { _ in cloneRefresh &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: MiliModel.ready)) { _ in cloneRefresh &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: LiveVoiceModel.ready)) { _ in cloneRefresh &+= 1 }
        .sheet(isPresented: Binding(get: { focus.showingCloneSheet }, set: { focus.showingCloneSheet = $0 })) {
            if let ctx = LiveVoiceModel.context {
                NavigationStack {
                    CloneVoiceView(
                        core: ctx.core,
                        dataDir: ctx.dataDir,
                        language: book.rawValue,
                        previewSentence: focus.line(book),
                        onSaved: { saved in
                            focus.showingCloneSheet = false
                            if let v = ClonedVoices.resolveVoice(saved.id) {
                                focus.pick(v, book: book)
                            }
                        },
                        onClose: { focus.showingCloneSheet = false }
                    )
                }
                .presentationBackground(YYColor.card)
                #if os(macOS)
                .frame(width: CloneCardPage<EmptyView>.macWidth)
                .fixedSize(horizontal: false, vertical: true)
                #endif
            }
        }
        .sheet(isPresented: Binding(get: { cloneDetailID != nil }, set: { if !$0 { cloneDetailID = nil } })) {
            if let id = cloneDetailID, let ctx = LiveVoiceModel.context {
                NavigationStack {
                    ClonedCardDetailView(
                        entryID: id,
                        core: ctx.core,
                        dataDir: ctx.dataDir,
                        language: book.rawValue,
                        onDeleted: { cloneDetailID = nil }
                    )
                }
                .presentationBackground(YYColor.card)
                #if os(macOS)
                .frame(width: CloneCardPage<EmptyView>.macWidth)
                .fixedSize(horizontal: false, vertical: true)
                #endif
            }
        }
    }

    @ViewBuilder private func offlineStatusStrip(_ detail: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                SettingsPill(String(localized: "本机离线"), tone: .quiet)
                Text(detail)
                    .font(.yy(size: 11)).foregroundStyle(YYColor.t3).fixedSize()
                Spacer(minLength: 4)
            }
            VStack(alignment: .leading, spacing: 4) {
                SettingsPill(String(localized: "本机离线"), tone: .quiet)
                Text(detail)
                    .font(.yy(size: 11)).foregroundStyle(YYColor.t3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 6)
    }

    #if os(macOS)
    @ViewBuilder private var offlineDownloadButton: some View {
        let miliDl = MiliDownload.shared
        let pokkaDl = PokkaDownload.shared
        let neuDl = NeuTtsDownload.shared
        let kokoroDl = KokoroDownload.shared
        if source == .mili, !MiliModel.isInstalled {
            let downloadingFrac: Double? = {
                if case .downloading(let frac) = miliDl.phase { return frac }
                return nil
            }()
            let pausedFrac: Double? = {
                if case .paused(let frac) = miliDl.phase { return frac }
                return nil
            }()
            let failed = miliDl.phase == .failed
            let tip: String = {
                if let frac = downloadingFrac {
                    return String(localized: "正在下载米粒离线语音 \(Int((frac * 100).rounded()))% · 点击暂停")
                }
                if let frac = pausedFrac {
                    return String(localized: "已暂停下载 \(Int((frac * 100).rounded()))% · 点击继续")
                }
                if failed {
                    return String(localized: "继续下载米粒离线语音（约 \(MiliModel.totalMegabytesLabel)）")
                }
                return String(localized: "下载米粒离线语音（约 \(MiliModel.totalMegabytesLabel)）")
            }()
            Button {
                if downloadingFrac != nil {
                    miliDl.pause()
                } else {
                    miliDl.start()
                }
            } label: {
                offlineDownloadButtonLabel(
                    downloadingFrac: downloadingFrac,
                    pausedFrac: pausedFrac,
                    failed: failed,
                    runtimeReady: true
                )
            }
            .buttonStyle(HoverSquareStyle(on: false))
            .help(tip)
            .accessibilityLabel(Text(tip))
        } else if source == .pokka, !PokkaModel.isAnyInstalled, !PokkaModel.deviceUnsupported {
            let tier = pokkaDl.preferredTier
            let mb = PokkaModel.megabytes(for: tier)
            let pPhase = pokkaDl.phase(for: tier)
            let downloadingFrac: Double? = {
                if case .downloading(let frac) = pPhase { return frac }
                return nil
            }()
            let pausedFrac: Double? = {
                if case .paused(let frac) = pPhase { return frac }
                return nil
            }()
            let failed = pPhase == .failed
            let tip: String = {
                if let frac = downloadingFrac {
                    return String(localized: "正在下载 Pokka 离线语音 \(Int((frac * 100).rounded()))% · 点击暂停")
                }
                if let frac = pausedFrac {
                    return String(localized: "已暂停下载 \(Int((frac * 100).rounded()))% · 点击继续")
                }
                if failed {
                    return String(localized: "继续下载 Pokka 离线语音（约 \(mb) MB）")
                }
                return String(localized: "下载 Pokka 离线语音（约 \(mb) MB）")
            }()
            Button {
                if downloadingFrac != nil {
                    pokkaDl.pause(tier: tier)
                } else {
                    pokkaDl.start(tier: tier)
                }
            } label: {
                offlineDownloadButtonLabel(
                    downloadingFrac: downloadingFrac,
                    pausedFrac: pausedFrac,
                    failed: failed,
                    runtimeReady: true
                )
            }
            .buttonStyle(HoverSquareStyle(on: false))
            .help(tip)
            .accessibilityLabel(Text(tip))
        } else if source == .neutts, !NeuTtsModel.isInstalled, !NeuTtsModel.deviceUnsupported {
            let runtimeReady = neuDl.runtimeAvailable
            let downloadingFrac: Double? = {
                if case .downloading(let frac) = neuDl.phase { return frac }
                return nil
            }()
            let pausedFrac: Double? = {
                if case .paused(let frac) = neuDl.phase { return frac }
                return nil
            }()
            let failed = neuDl.phase == .failed
            let tip: String = {
                if let frac = downloadingFrac {
                    return String(localized: "正在下载 NeuTTS 离线语音 \(Int((frac * 100).rounded()))% · 点击暂停")
                }
                if let frac = pausedFrac {
                    return String(localized: "已暂停下载 \(Int((frac * 100).rounded()))% · 点击继续")
                }
                if !runtimeReady {
                    return String(localized: "NeuTTS 离线语音（约 \(NeuTtsModel.totalMegabytes) MB）· 待内置原生引擎")
                }
                if failed {
                    return String(localized: "继续下载 NeuTTS 离线语音（约 \(NeuTtsModel.totalMegabytes) MB）")
                }
                return String(localized: "下载 NeuTTS 离线语音（约 \(NeuTtsModel.totalMegabytes) MB）")
            }()
            Button {
                if downloadingFrac != nil {
                    neuDl.pause()
                } else if !runtimeReady {
                    withAnimation(YYMotion.quick) { focus.toggleConfig(for: .neutts) }
                } else {
                    neuDl.start()
                }
            } label: {
                offlineDownloadButtonLabel(
                    downloadingFrac: downloadingFrac,
                    pausedFrac: pausedFrac,
                    failed: failed,
                    runtimeReady: runtimeReady
                )
            }
            .buttonStyle(HoverSquareStyle(on: false))
            .help(tip)
            .accessibilityLabel(Text(tip))
        } else if source == .kokoro, !KokoroModel.isInstalled, !KokoroModel.deviceUnsupported {
            let downloadingFrac: Double? = {
                if case .downloading(let frac) = kokoroDl.phase { return frac }
                return nil
            }()
            let pausedFrac: Double? = {
                if case .paused(let frac) = kokoroDl.phase { return frac }
                return nil
            }()
            let failed = kokoroDl.phase == .failed
            let tip: String = {
                if let frac = downloadingFrac {
                    return String(localized: "正在下载 Kokoro 离线语音 \(Int((frac * 100).rounded()))% · 点击暂停")
                }
                if let frac = pausedFrac {
                    return String(localized: "已暂停下载 \(Int((frac * 100).rounded()))% · 点击继续")
                }
                if failed {
                    return String(localized: "继续下载 Kokoro 离线语音（约 \(KokoroModel.totalMegabytes) MB）")
                }
                return String(localized: "下载 Kokoro 离线语音（约 \(KokoroModel.totalMegabytes) MB）")
            }()
            Button {
                if downloadingFrac != nil {
                    kokoroDl.pause()
                } else {
                    kokoroDl.start()
                }
            } label: {
                offlineDownloadButtonLabel(
                    downloadingFrac: downloadingFrac,
                    pausedFrac: pausedFrac,
                    failed: failed,
                    runtimeReady: true
                )
            }
            .buttonStyle(HoverSquareStyle(on: false))
            .help(tip)
            .accessibilityLabel(Text(tip))
        }
    }

    @ViewBuilder private func offlineDownloadButtonLabel(
        downloadingFrac: Double?,
        pausedFrac: Double?,
        failed: Bool,
        runtimeReady: Bool
    ) -> some View {
        Group {
            if let frac = downloadingFrac {
                HStack(spacing: 5) {
                    ZStack {
                        Circle().stroke(YYColor.line, lineWidth: 1.5)
                        Circle()
                            .trim(from: 0, to: max(0.08, min(1, frac)))
                            .stroke(YYTint.standard.accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        HStack(spacing: 1.5) {
                            RoundedRectangle(cornerRadius: 0.6).fill(YYColor.t2).frame(width: 1.5, height: 5)
                            RoundedRectangle(cornerRadius: 0.6).fill(YYColor.t2).frame(width: 1.5, height: 5)
                        }
                    }
                    .frame(width: 14, height: 14)
                    Text("\(Int((frac * 100).rounded()))%")
                        .font(.yy(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(YYTint.standard.accent)
                }
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 28)
            } else if let frac = pausedFrac {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        ZStack {
                            Circle().stroke(YYColor.line, lineWidth: 1.5)
                            Circle()
                                .trim(from: 0, to: max(0.08, min(1, frac)))
                                .stroke(YYColor.t2, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            PlayGlyph(playing: false, size: 5)
                                .foregroundStyle(YYColor.t1)
                                .offset(x: 0.5)
                        }
                        .frame(width: 14, height: 14)
                        Text("已暂停 \(Int((frac * 100).rounded()))%")
                            .font(.yy(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t2)
                    }
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .frame(height: 28)

                    HStack(spacing: 4) {
                        ZStack {
                            Circle().stroke(YYColor.line, lineWidth: 1.5)
                            Circle()
                                .trim(from: 0, to: max(0.08, min(1, frac)))
                                .stroke(YYColor.t2, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            PlayGlyph(playing: false, size: 5)
                                .foregroundStyle(YYColor.t1)
                                .offset(x: 0.5)
                        }
                        .frame(width: 14, height: 14)
                        Text("\(Int((frac * 100).rounded()))%")
                            .font(.yy(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t2)
                    }
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .frame(height: 28)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4.5) {
                        Image(systemName: "arrow.down.circle")
                            .font(.yy(size: 12, weight: .medium))
                        Text("下载")
                            .font(.yy(size: 11.5, weight: .medium))
                    }
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .frame(height: 28)

                    Image(systemName: "arrow.down.circle")
                        .font(.yy(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                        .fixedSize()
                }
                .foregroundStyle(failed ? YYColor.danger : (runtimeReady ? YYColor.t2 : YYColor.t3))
            }
        }
        .contentShape(.rect(cornerRadius: 8))
    }
    #endif

    @ViewBuilder private var gear: some View {
        let on = focus.isShowingConfig(for: source)
        let label = source.settingsLabel
        Button {
            withAnimation(YYMotion.quick) {
                focus.toggleConfig(for: source)
            }
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    Image(systemName: "gearshape")
                        .font(.yy(size: 12, weight: .medium))
                    Text("配置")
                        .font(.yy(size: 11.5, weight: on ? .semibold : .medium))
                }
                .fixedSize()
                .padding(.horizontal, 9)
                .frame(height: 28)

                Image(systemName: "gearshape")
                    .font(.yy(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
                    .fixedSize()
            }
            .foregroundStyle(on ? YYColor.t1 : YYColor.t2)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(on ? YYColor.card : .clear)
                    .shadow(color: on ? .black.opacity(0.08) : .clear, radius: 1.5, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(on ? YYColor.line : .clear, lineWidth: 0.5)
            )
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(HoverSquareStyle(on: false))
        .help(label)
        .accessibilityLabel(label)
    }

    private func send(_ text: String) {
        focus.send(text, book: focus.book)
        draft = ""
        typing = false
    }

    private func resetFishState() {
        fishSearchText = ""
        fishActiveQuery = nil
        fishSearchResults = []
        fishSearchPage = 0
        fishSearchTotal = 0
        fishSearchHasMore = false
        fishSearching = false
        fishSearchError = nil
        fishLoadingMore = false
        fishLoadMoreError = nil
        fishAddOpen = false
        fishRefInput = ""
        fishRefName = ""
        fishAddingRef = false
        fishAddError = nil
        fishAddStatus = nil
    }

    private func runFishSearch(provider: CloudVoice.Provider, query: String, page: Int, append: Bool) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !fishSearching else { return }
        fishActiveQuery = trimmed
        fishSearching = true
        fishSearchError = nil
        if !append {
            fishSearchResults = []
            fishSearchPage = 0
            fishSearchTotal = 0
            fishSearchHasMore = false
        }
        Task {
            do {
                let res = try await CloudVoice.searchFishVoices(for: provider, query: trimmed, pageNumber: page)
                guard fishActiveQuery == trimmed else { return }
                if append {
                    var seen = Set(fishSearchResults.map(\.id))
                    for v in res.voices where seen.insert(v.id).inserted {
                        fishSearchResults.append(v)
                    }
                } else {
                    fishSearchResults = res.voices
                }
                fishSearchPage = res.pageNumber
                fishSearchTotal = res.total > 0 ? res.total : fishSearchResults.count
                fishSearchHasMore = res.hasMore
                fishSearching = false
            } catch {
                guard fishActiveQuery == trimmed else { return }
                fishSearching = false
                fishSearchError = Library.userMessage(for: error, fallback: String(localized: "搜索社区音色失败，请稍后重试"))
            }
        }
    }

    private func submitFishCustomRef(provider: CloudVoice.Provider) {
        let raw = fishRefInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !fishAddingRef else { return }
        fishAddingRef = true
        fishAddError = nil
        fishAddStatus = nil
        let customName = fishRefName
        Task {
            do {
                let added = try await CloudVoice.addCustomFishVoice(for: provider, rawInput: raw, customName: customName)
                fishAddingRef = false
                fishRefInput = ""
                fishRefName = ""
                fishAddStatus = String(localized: "已添加「\(added.name)」")
                fishActiveQuery = nil
                focus.reload()
            } catch {
                fishAddingRef = false
                fishAddError = Library.userMessage(for: error, fallback: String(localized: "添加自定义音色失败，请核对后重试"))
            }
        }
    }

    @ViewBuilder
    private func fishCatalogBar(provider: CloudVoice.Provider) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t3)
                    TextField(String(localized: "搜索 Fish 社区音色…"), text: $fishSearchText)
                        .textFieldStyle(.plain)
                        .font(.yy(size: 12))
                        .foregroundStyle(YYColor.t1)
                        .onSubmit {
                            runFishSearch(provider: provider, query: fishSearchText, page: 1, append: false)
                        }
                    if !fishSearchText.isEmpty || fishActiveQuery != nil {
                        Button {
                            fishSearchText = ""
                            fishActiveQuery = nil
                            fishSearchResults = []
                            fishSearchError = nil
                            fishSearchHasMore = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.yy(size: 12))
                                .foregroundStyle(YYColor.t3)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("清空搜索"))
                    }
                    if !fishSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            runFishSearch(provider: provider, query: fishSearchText, page: 1, append: false)
                        } label: {
                            if fishSearching {
                                ProgressView().controlSize(.mini)
                            } else {
                                Text("搜索")
                                    .font(.yy(size: 11, weight: .semibold))
                                    .foregroundStyle(YYColor.t1)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(fishSearching)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(YYColor.card, in: .rect(cornerRadius: 9))
                .ring(YYColor.line, radius: 9)

                Button {
                    withAnimation(YYMotion.standard) {
                        fishAddOpen.toggle()
                        fishAddError = nil
                        fishAddStatus = nil
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: fishAddOpen ? "chevron.up" : "plus")
                            .font(.yy(size: 10, weight: .semibold))
                        Text("音色 ID")
                            .font(.yy(size: 11, weight: .medium))
                    }
                    .foregroundStyle(fishAddOpen ? YYColor.t1 : YYColor.t2)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(YYColor.card, in: .rect(cornerRadius: 9))
                    .ring(fishAddOpen ? YYColor.t2.opacity(0.4) : YYColor.line, radius: 9)
                }
                .buttonStyle(.plain)
                .help(Text("手动添加自定义音色 ID"))
            }

            if fishAddOpen {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        TextField(String(localized: "粘贴音色 ID 或 fish.audio 音色链接"), text: $fishRefInput)
                            .textFieldStyle(.plain)
                            .font(.yy(size: 11.5, design: .monospaced))
                            .foregroundStyle(YYColor.t1)
                            .padding(.horizontal, 9)
                            .frame(height: 28)
                            .background(YYColor.bg, in: .rect(cornerRadius: 7))
                            .ring(fishAddError != nil ? YYColor.danger : YYColor.line, radius: 7)
                            .onSubmit { submitFishCustomRef(provider: provider) }

                        Button {
                            submitFishCustomRef(provider: provider)
                        } label: {
                            Group {
                                if fishAddingRef {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Text("添加")
                                        .font(.yy(size: 11.5, weight: .semibold))
                                        .foregroundStyle(YYColor.ok)
                                }
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(YYColor.ok.opacity(0.12), in: .rect(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .disabled(fishAddingRef || fishRefInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    TextField(String(localized: "音色名称（可选，留空自动识别）"), text: $fishRefName)
                        .textFieldStyle(.plain)
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t1)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(YYColor.bg, in: .rect(cornerRadius: 7))
                        .ring(YYColor.line, radius: 7)
                        .onSubmit { submitFishCustomRef(provider: provider) }

                    if let fishAddError {
                        Text(fishAddError)
                            .font(.yy(size: 10.5))
                            .foregroundStyle(YYColor.danger)
                    } else if let fishAddStatus {
                        Text(fishAddStatus)
                            .font(.yy(size: 10.5))
                            .foregroundStyle(YYColor.ok)
                    }
                }
                .padding(8)
                .background(YYColor.card, in: .rect(cornerRadius: 10))
                .ring(YYColor.line, radius: 10)
            }
        }
    }

    @ViewBuilder
    private func fishSearchSection(provider: CloudVoice.Provider, query: String, book: VoiceBook) -> some View {
        HStack(spacing: 8) {
            Text(fishSearchTotal > 0
                 ? String(localized: "搜索「\(query)」· 共 \(fishSearchTotal) 个")
                 : String(localized: "搜索「\(query)」"))
                .font(.yy(size: 11))
                .foregroundStyle(YYColor.t3)
                .lineLimit(1)
            Spacer()
            Button {
                fishSearchText = ""
                fishActiveQuery = nil
                fishSearchResults = []
                fishSearchError = nil
                fishSearchHasMore = false
            } label: {
                Text("返回全部")
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(YYColor.t2)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 6)

        if fishSearching && fishSearchResults.isEmpty {
            HStack {
                Spacer()
                ProgressView().controlSize(.small)
                Spacer()
            }
            .padding(.vertical, 18)
        } else if let err = fishSearchError, fishSearchResults.isEmpty {
            VStack(spacing: 6) {
                Text(err)
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.danger)
                    .multilineTextAlignment(.center)
                Button(String(localized: "重试")) {
                    runFishSearch(provider: provider, query: query, page: 1, append: false)
                }
                .buttonStyle(.plain)
                .font(.yy(size: 11, weight: .semibold))
                .foregroundStyle(YYColor.t1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        } else if fishSearchResults.isEmpty {
            Text("未找到匹配的 Fish 音色，也可点上方「+ 音色 ID」直接添加")
                .font(.yy(size: 11))
                .foregroundStyle(YYColor.t3)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        } else {
            ForEach(fishSearchResults, id: \.id) { v in
                VoiceMessage(voice: v, book: book)
                    .id(v.id)
            }
            if let err = fishSearchError {
                Text(err)
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.danger)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
            }
            if fishSearchHasMore {
                HStack {
                    Spacer()
                    Button {
                        runFishSearch(provider: provider, query: query, page: fishSearchPage + 1, append: true)
                    } label: {
                        HStack(spacing: 6) {
                            if fishSearching {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.down.circle").font(.yy(size: 11))
                            }
                            Text("加载更多搜索结果")
                                .font(.yy(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(YYColor.t1)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(YYColor.card, in: .capsule)
                        .ring(YYColor.line, radius: 15)
                    }
                    .buttonStyle(.plain)
                    .disabled(fishSearching)
                    Spacer()
                }
                .padding(.top, 10)
                .padding(.bottom, 6)
            }
        }
    }

    @ViewBuilder
    private func fishPaginationFooter(provider: CloudVoice.Provider) -> some View {
        let meta = CloudVoice.fishCatalogMeta(for: provider)
        if meta.hasMore {
            VStack(spacing: 6) {
                Button {
                    guard !fishLoadingMore else { return }
                    fishLoadingMore = true
                    fishLoadMoreError = nil
                    Task {
                        do {
                            _ = try await CloudVoice.loadMoreFishVoices(for: provider)
                            fishLoadingMore = false
                            focus.reload()
                        } catch {
                            fishLoadingMore = false
                            fishLoadMoreError = Library.userMessage(for: error, fallback: String(localized: "加载社区音色失败，请稍后重试"))
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if fishLoadingMore {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.down.circle").font(.yy(size: 11))
                        }
                        Text("加载更多社区音色")
                            .font(.yy(size: 11.5, weight: .medium))
                        if meta.total > 0 {
                            Text("· 已加载 \(provider.voiceCount) / \(meta.total)")
                                .font(.yy(size: 10.5))
                                .foregroundStyle(YYColor.t3)
                        } else {
                            Text("· 第 \(meta.pageNumber + 1) 页")
                                .font(.yy(size: 10.5))
                                .foregroundStyle(YYColor.t3)
                        }
                    }
                    .foregroundStyle(YYColor.t1)
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .background(YYColor.card, in: .capsule)
                    .ring(YYColor.line, radius: 15)
                }
                .buttonStyle(.plain)
                .disabled(fishLoadingMore)

                if let err = fishLoadMoreError {
                    Text(err)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.danger)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
            .padding(.bottom, 6)
        } else if meta.total > 0 {
            Text("已加载全部 \(meta.total) 个社区音色")
                .font(.yy(size: 10.5))
                .foregroundStyle(YYColor.t3)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)
                .padding(.bottom, 6)
        }
    }

    private func scrollKey(_ book: VoiceBook) -> String {
        let sourceKey = switch source {
        case .mili: "mili"
        case .pokka: "pokka"
        case .neutts: "neutts"
        case .kokoro: "kokoro"
        case .mac: "mac"
        case .cloud(let p): "cloud.\(p.rawValue)"
        }
        return "\(sourceKey)-\(book.rawValue)"
    }

    /// ↑↓ the next voice and hear it, space to stop or play, return to choose it, esc to leave it.
    private func key(_ code: UInt16, book: VoiceBook, order: [any Voice]) -> Bool {
        let currentID = book.current?.id
        let at = focus.listening ?? currentID
        switch code {
        case 125, 126:
            guard let i = order.firstIndex(where: { $0.id == at }) else { return false }
            let next = order[max(0, min(order.count - 1, i + (code == 125 ? 1 : -1)))]
            if next.id != at || PreviewState.shared.voiceID != next.id {
                Voices.stopPreview()
                focus.listen(next, text: focus.line(book))
                keyboardScrollID = next.id
            }
            return true
        case 49:
            guard let v = order.first(where: { $0.id == at }) else { return false }
            focus.listen(v, text: focus.line(book))
            return true
        case 36:
            guard let id = focus.listening, id != currentID, let v = order.first(where: { $0.id == id }) else { return false }
            focus.pick(v, book: book)
            return true
        case 53:
            guard let id = focus.listening, id != currentID else { return false }
            Voices.stopPreview()
            focus.listening = nil
            return true
        default:
            return false
        }
    }
}

/// Language tabs (pinned 中文书 / 英文书 / 日文书 / 法文书 + compact 添加语种 menu for additional languages).
private struct BookSegments: View {
    let selection: VoiceBook
    let choose: (VoiceBook) -> Void

    private var visibleTabs: [VoiceBook] {
        var tabs = VoiceBook.pinned
        if !tabs.contains(selection) {
            tabs.append(selection)
        }
        return tabs
    }

    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(visibleTabs) { b in
                    let on = b == selection
                    Button { choose(b) } label: {
                        Text(b.title).font(.yy(size: 11.5, weight: on ? .medium : .regular)).foregroundStyle(on ? YYColor.t1 : YYColor.t2)
                            .padding(.horizontal, 9).frame(height: 22.7)
                            .background {
                                if on { RoundedRectangle(cornerRadius: 6).fill(YYColor.card).shadow(color: .black.opacity(0.08), radius: 1, y: 1) }
                            }
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(YYColor.inset, in: .rect(cornerRadius: 8))

            Menu {
                ForEach(VoiceBook.extra) { b in
                    Button {
                        VoiceBook.enableExtra(b)
                        choose(b)
                    } label: {
                        if selection == b {
                            Label(b.title, systemImage: "checkmark")
                        } else {
                            Text(b.title)
                        }
                    }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.yy(size: 10.5, weight: .semibold))
                    .foregroundStyle(YYColor.t2)
                    .frame(width: 24, height: 24)
                    .background(YYColor.inset, in: .rect(cornerRadius: 7))
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            #else
            .buttonStyle(.plain)
            #endif
            .fixedSize()
            .help(Text("添加语种"))
            .accessibilityLabel(Text("添加语种"))
        }
        .fixedSize()
    }
}

/// The box under the voices: “ for a ready line, what you type, how much of it, ↑ to send.
private struct VoiceComposer: View {
    let book: VoiceBook
    @Binding var draft: String
    @Binding var linesOpen: Bool
    var typing: FocusState<Bool>.Binding
    private static let limit = 120
    #if os(macOS)
    private static let prompt = String(localized: "输入或粘贴任意文字进行试听对比")
    #else
    private static let prompt = String(localized: "输入任意文字进行试听对比")
    #endif
    private var focus: ListeningFocus { .shared }

    var body: some View {
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        HStack(spacing: 8) {
            ReadyLinesToggle(open: $linesOpen, help: Text("换一段示例"))
            TextField("", text: $draft, prompt: Text(book == .en ? "Type a line for them to read" : Self.prompt)
                .font(.yy(size: 12)).foregroundStyle(YYColor.t3))
                .textFieldStyle(.plain)
                .font(.custom("Songti SC", size: 13))
                .foregroundStyle(YYColor.t1)
                .focused(typing)
                .onSubmit(send)
                .onChange(of: draft) { _, new in if new.count > Self.limit { draft = String(new.prefix(Self.limit)) } }
                .padding(.leading, 2)
                .offset(y: 2)
            #if os(macOS)
            Text(draft.isEmpty ? String(localized: "按回车应用") : "\(draft.count) / \(Self.limit)")
                .font(.yy(size: 10.5).monospacedDigit()).foregroundStyle(YYColor.t3).fixedSize()
            #else
            if !draft.isEmpty {
                Text("\(draft.count) / \(Self.limit)").font(.yy(size: 10.5).monospacedDigit()).foregroundStyle(YYColor.t3).fixedSize()
            }
            #endif
            ComposerSendButton(ready: !empty, help: Text("应用到全部音色"), action: send)
        }
        .padding(.leading, 6).padding(.trailing, 6)
        .composerBox()
    }

    private func send() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        focus.send(draft, book: book)
        draft = ""
        typing.wrappedValue = false
    }
}

extension View {
    /// The white capsule a composer sits in.
    func composerBox() -> some View {
        frame(height: 40)
            .background(YYColor.card, in: .capsule)
            .ring(YYColor.line, radius: 20)
            .shadow(color: Color(yy: YYRGBA(51, 46, 41, 0.04)), radius: 1, y: 1)
    }
}

/// “ at the start of a box: opens the ready lines over it.
struct ReadyLinesToggle: View {
    @Binding var open: Bool
    let help: Text

    var body: some View {
        Button { open.toggle() } label: {
            SVGShape(d: VoiceGlyph.quote).fill(open ? YYColor.t1 : YYColor.t2)
                .frame(width: 14, height: 14)
                .frame(width: 28, height: 28)
                .background(open ? YYColor.inset : .clear, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// ↑ at the end of a box.
struct ComposerSendButton: View {
    let ready: Bool
    let help: Text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            SVGShape(d: VoiceGlyph.send, box: 12).stroke(YYColor.card, lineWidth: 2)
                .frame(width: 12, height: 12)
                .frame(width: 28, height: 28).background(YYColor.t1, in: .circle).contentShape(.circle)
        }
        .buttonStyle(.plain)
        // Not .disabled: that dims it again on top of this. `action` does nothing while it isn't ready.
        // As one: faded apart, the circle shows through the arrow.
        .compositingGroup()
        .opacity(ready ? 1 : 0.25)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The card the ready lines float in. No `width`: as wide as it's given.
struct ReadyLinesCard<Content: View>: View {
    var width: CGFloat?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(5)
            .frame(width: width)
            .background(YYColor.card, in: .rect(cornerRadius: 12))
            .ring(YYColor.line, radius: 12)
            .shadow(color: Color(yy: YYRGBA(40, 36, 32, 0.16)), radius: 16, y: 12)
    }
}

/// The ready lines, over the box.
private struct QuickLines: View {
    let book: VoiceBook
    let useDaily: () -> Void
    let send: (String) -> Void
    let fill: (String) -> Void
    private var focus: ListeningFocus { .shared }

    var body: some View {
        let dailyLabel = book == .en ? "Daily quote" : String(localized: "每日一言")
        let usingDaily = !focus.hasCustomLine(book)
        let daily = DailyQuote.shared.current(book.rawValue)
        ReadyLinesCard(width: 330) {
            QuickLine(name: usingDaily ? String(localized: "\(dailyLabel) · 正在用") : dailyLabel, line: daily.text, action: useDaily)
            ForEach(book.quickLines, id: \.name) { q in
                let using = focus.hasCustomLine(book) && focus.line(book) == q.line
                QuickLine(name: using ? String(localized: "\(q.name) · 正在用") : q.name, line: q.line) { send(q.line) }
            }
            if book == .zh || book == .en {
                QuickLine(name: book == .zh ? String(localized: "书里的一句") : "From a book", line: book.bookLine.hint) { fill(book.bookLine.line) }
            }
        }
    }
}

/// One ready line. Without a `name` it's a question or a remark that says what it is, and may take
/// a second line rather than lose its end.
struct QuickLine: View {
    var name: String?
    let line: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                if let name { Text(name).font(.yy(size: 11, weight: .medium)).foregroundStyle(YYColor.t3) }
                Text(line).font(.custom("Songti SC", size: 12.5)).foregroundStyle(YYColor.t1).lineLimit(name == nil ? 2 : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(hovering ? YYColor.t1.opacity(0.04) : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

#if os(macOS)
/// Keys pressed in this window while nothing is being typed.
private struct VoiceKeys: NSViewRepresentable {
    let handle: (UInt16) -> Bool

    final class Host: NSView {
        var handle: ((UInt16) -> Bool)?
        nonisolated(unsafe) private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            monitor.map(NSEvent.removeMonitor)
            monitor = nil
            guard let window else { return }
            // Otherwise the box takes the keyboard as the page opens.
            DispatchQueue.main.async { [weak window] in window?.makeFirstResponder(nil) }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return event }
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let window = self.window, event.window === window,
                          !(window.firstResponder is NSText) else { return false }
                    return self.handle?(event.keyCode) ?? false
                }
                return handled ? nil : event
            }
        }

        deinit { monitor.map(NSEvent.removeMonitor) }
    }

    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ host: Host, context: Context) { host.handle = handle }
}

/// 顶部声音来源切换栏：
/// 1. 常规 2–4 个来源时使用精简短名整排完整展示，绝不半字截断；
/// 2. 连接更多云端来源超出宽度时，自动折叠为「常驻项 + 当前项 + ▾ 更多来源菜单」，保证选中项始终完整可见；
/// 3. 极窄分栏下自动退化为紧凑下拉胶囊。
private struct SourceTabs: View {
    let selection: VoiceSource
    @Namespace private var tabSpace
    @State private var hovered: VoiceSource?
    private var focus: ListeningFocus { .shared }

    var body: some View {
        let sources = VoiceSource.all.filter(\.isSetUp)
        ViewThatFits(in: .horizontal) {
            track {
                ForEach(sources, id: \.self) { s in
                    tabButton(s, group: "full")
                }
            }
            if sources.count > 2 {
                compactBar(sources)
            }
            singleMenu(sources)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func compactBar(_ sources: [VoiceSource]) -> some View {
        let visible = Self.pinnedSources(sources, selection: selection, limit: min(3, sources.count))
        let hidden = sources.filter { !visible.contains($0) }
        return track {
            ForEach(visible, id: \.self) { s in
                tabButton(s, group: "compact")
            }
            overflowMenu(hidden)
        }
    }

    private static func pinnedSources(_ sources: [VoiceSource], selection: VoiceSource, limit: Int) -> [VoiceSource] {
        guard sources.count > limit else { return sources }
        var kept = Array(sources.prefix(max(1, limit - 1)))
        if !kept.contains(selection) {
            kept.append(selection)
        } else if let next = sources.first(where: { !kept.contains($0) }) {
            kept.append(next)
        }
        return kept
    }

    private func track<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 2) {
            content()
        }
        .padding(2.5)
        .background(YYColor.inset, in: .rect(cornerRadius: 9.5))
    }

    private func tabButton(_ s: VoiceSource, group: String) -> some View {
        let on = s == selection
        let isHover = hovered == s
        let muted = s == .mac && !on
        return Button {
            withAnimation(.easeOut(duration: YYMotion.reduce ? 0 : 0.16)) {
                focus.open(s)
            }
        } label: {
            HStack(spacing: 5.5) {
                ServiceTile(mark: s.mark, size: 18)
                    .opacity(muted ? 0.68 : 1)
                Text(s.tabTitle)
                    .font(.yy(size: 11.5, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? YYColor.t1 : (muted ? YYColor.t3 : YYColor.t2))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.leading, 5)
            .padding(.trailing, 8.5)
            .frame(height: 26)
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(YYColor.card)
                        .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
                        .matchedGeometryEffect(id: "activeSourceTab.\(group)", in: tabSpace)
                } else if isHover {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(YYColor.t1.opacity(0.04))
                }
            }
            .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = s }
            else if hovered == s { hovered = nil }
        }
        .help(Text(s.tabHelp))
    }

    private func sourceDropdownEntries(_ items: [VoiceSource]) -> [YYPaperDropdownEntry] {
        items.map { s in
            let detail: String? = switch s {
            case .mili, .pokka, .neutts, .kokoro, .mac: String(localized: "本机离线")
            case .cloud(let p): p.isFreeOnline ? String(localized: "免密钥") : String(localized: "云端")
            }
            return .option(
                id: "src-\(String(describing: s))",
                title: s.tabTitle,
                detail: detail,
                leading: AnyView(ServiceTile(mark: s.mark, size: 17)),
                selected: s == selection
            ) {
                withAnimation(.easeOut(duration: YYMotion.reduce ? 0 : 0.16)) {
                    focus.open(s)
                }
            }
        } + (items.isEmpty ? [] : [.divider(id: "src-add-div")]) + [
            .option(
                id: "src-add",
                title: String(localized: "添加声音来源…"),
                leading: AnyView(ServiceTile(mark: .add, size: 17))
            ) {
                focus.addingProvider = nil
                focus.addingSheet = true
            },
        ]
    }

    private func overflowMenu(_ hidden: [VoiceSource]) -> some View {
        YYPaperDropdown(
            entries: sourceDropdownEntries(hidden),
            align: .trailing,
            minWidth: 184
        ) {
            HStack(spacing: 3) {
                if !hidden.isEmpty {
                    Text("+\(hidden.count)")
                        .font(.yy(size: 10.5, weight: .medium).monospacedDigit())
                }
                Image(systemName: "chevron.down")
                    .font(.yy(size: 8.5, weight: .semibold))
            }
            .foregroundStyle(YYColor.t2)
            .padding(.horizontal, 7)
            .frame(height: 26)
            .contentShape(.rect(cornerRadius: 7))
        }
        .fixedSize()
        .help(Text("更多声音来源"))
    }

    private func singleMenu(_ sources: [VoiceSource]) -> some View {
        YYPaperDropdown(
            entries: sourceDropdownEntries(sources),
            align: .leading,
            minWidth: 188
        ) {
            HStack(spacing: 6) {
                ServiceTile(mark: selection.mark, size: 18)
                Text(selection.tabTitle)
                    .font(.yy(size: 12, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.yy(size: 8.5, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
            }
            .padding(.leading, 6)
            .padding(.trailing, 9)
            .frame(height: 28)
            .background(YYColor.card, in: .rect(cornerRadius: 8))
            .ring(YYColor.line, radius: 8)
        }
        .fixedSize()
    }
}

#endif

/// Voices as the ear hears them: 女声, 男声, then the rest. The system's say which they are; the
/// clouds' don't, so theirs are one group.
struct VoiceGroup {
    let title: String
    let voices: [any Voice]

    static func groups(_ voices: [any Voice], source: VoiceSource = .neutts) -> [VoiceGroup] {
        let voices = Voices.unique(voices)
        var out: [VoiceGroup] = []
        switch source {
        case .cloud:
            return voices.isEmpty ? [] : [VoiceGroup(title: String(localized: "\(voices.count) 位"), voices: voices)]
        case .mili:
            let mili = voices.filter { $0.id.hasPrefix("mili.") }
            if !mili.isEmpty {
                out.append(VoiceGroup(title: String(localized: "米粒 · 中英双语本机离线"), voices: mili))
            }
            return out
        case .pokka:
            let pokka = voices.filter { $0.id.hasPrefix("pokka.") }
            if !pokka.isEmpty {
                let heading = PokkaModel.activeTier == .standard
                    ? String(localized: "Pokka 1.1 标准版 · 25 语本机离线")
                    : String(localized: "Pokka 1.1 · 多语种本机离线")
                out.append(VoiceGroup(title: heading, voices: pokka))
            }
            let mine = voices.filter { $0.id.hasPrefix("cloned.") }
            if !mine.isEmpty {
                out.append(VoiceGroup(title: String(localized: "我的克隆"), voices: mine))
            }
            return out
        case .neutts:
            let neutts = voices.filter { $0.id.hasPrefix("neutts.") }
            if !neutts.isEmpty {
                out.append(VoiceGroup(title: String(localized: "NeuTTS Mini 1 · 9 语本机离线"), voices: neutts))
            }
            let mine = voices.filter { $0.id.hasPrefix("cloned.") }
            if !mine.isEmpty {
                out.append(VoiceGroup(title: String(localized: "我的克隆"), voices: mine))
            }
            return out
        case .kokoro:
            let kokoro = voices.filter { $0.id.hasPrefix("kokoro.") }
            if !kokoro.isEmpty {
                out.append(VoiceGroup(title: String(localized: "Kokoro 本机离线"), voices: kokoro))
            }
            let recommended = voices.filter { $0.id.hasPrefix("card.b.") }
            if !recommended.isEmpty {
                out.append(VoiceGroup(title: String(localized: "内置角色声音"), voices: recommended))
            }
            let mine = voices.filter { $0.id.hasPrefix("cloned.") || $0.id.hasPrefix("card.d.") }
            if !mine.isEmpty {
                out.append(VoiceGroup(title: String(localized: "我的克隆"), voices: mine))
            }
            return out
        case .mac:
            let sys = voices.compactMap { $0 as? SystemVoice }
            for (g, t) in [(AVSpeechSynthesisVoiceGender.female, String(localized: "系统自带 · 女声")),
                           (.male, String(localized: "系统自带 · 男声")),
                           (.unspecified, String(localized: "系统自带"))] {
                let vs = sys.filter { $0.gender == g }
                if !vs.isEmpty { out.append(VoiceGroup(title: t, voices: vs)) }
            }
            return out
        }
    }
}

/// A line across, words in the middle: as a chat's date.
private struct DayLine: View {
    let title: String
    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(YYColor.line).frame(height: 0.5)
            Text(title).font(.yy(size: 10.5)).foregroundStyle(YYColor.t3).fixedSize().frame(height: 15.2)
            Rectangle().fill(YYColor.line).frame(height: 0.5)
        }
        .padding(.horizontal, 10)
        .padding(.top, 13).padding(.bottom, 4)
    }
}

/// Default trial line before you type your own: a quiet literary card (no fake "我" avatar), tappable to swap.
private struct DailyQuoteCard: View {
    let quote: DailyQuote.Entry
    let refreshing: Bool
    let onRefresh: () -> Void
    @State private var spin = 0.0
    @State private var hovering = false

    var body: some View {
        Button {
            guard !refreshing else { return }
            withAnimation(YYMotion.standard) { spin += 180 }
            onRefresh()
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    SVGShape(d: VoiceGlyph.quote)
                        .fill(YYColor.t3)
                        .frame(width: 11, height: 11)
                    Text("每日一言")
                        .font(.yy(size: 10.5, weight: .semibold))
                        .foregroundStyle(YYColor.t2)
                    if !quote.source.isEmpty {
                        Text("· \(quote.source)")
                            .font(.yy(size: 10.5))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 3.5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                            .rotationEffect(.degrees(spin))
                        Text("换一句")
                            .font(.yy(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(hovering ? YYColor.t1 : YYColor.t3)
                }
                Text(quote.text)
                    .font(.custom("Songti SC", size: 13))
                    .lineSpacing(3.7)
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(quote.text)
                    .transition(YYMotion.swap)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(YYColor.card, in: .rect(cornerRadius: 12))
            .ring(hovering ? YYColor.t3.opacity(0.6) : YYColor.line, radius: 12)
            .shadow(color: Color(yy: YYRGBA(51, 46, 41, 0.04)), radius: 1, y: 1)
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(DailyQuotePressStyle())
        .onHover { hovering = $0 }
        .accessibilityLabel(Text("每日一言：\(quote.text)"))
        .accessibilityHint(Text("换一句"))
    }
}

private struct DailyQuotePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !YYMotion.reduce ? 0.985 : 1)
            .animation(YYMotion.quick, value: configuration.isPressed)
    }
}

/// What every voice says back: your line as a light ice-blue chat bubble (`#F4F8FE` / `#DEE3F4`)
/// on the right with `我`, hugging short text tightly and showing a quiet always-visible
/// `回到每日一言` link directly underneath.
private struct YourLine: View {
    let text: String
    let onReset: () -> Void
    @State private var hoveringReset = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        #if os(macOS)
        let widest: CGFloat = 290, room: CGFloat = 24
        #else
        let widest: CGFloat = 230, room: CGFloat = 20
        #endif
        let bubbleFill = scheme == .dark
            ? Color(yy: YYRGBA(38, 49, 68))
            : Color(yy: YYRGBA(244, 248, 254))
        let bubbleRing = scheme == .dark
            ? Color(yy: YYRGBA(66, 84, 116, 0.7))
            : Color(yy: YYRGBA(222, 227, 244))

        VStack(alignment: .trailing, spacing: 4) {
            HStack(alignment: .top, spacing: 10) {
                Spacer(minLength: room)
                Text(text)
                    .font(.custom("Songti SC", size: 13))
                    .lineSpacing(3.7)
                    .foregroundStyle(YYColor.t1)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(bubbleFill, in: .rect(cornerRadius: 14))
                    .ring(bubbleRing, radius: 14)
                    .frame(maxWidth: widest, alignment: .trailing)

                // As big as the voices' own heads down the list.
                Text("我")
                    .font(.yy(size: 13, weight: .semibold))
                    .foregroundStyle(YYColor.t2)
                    .frame(width: 34, height: 34)
                    .background(YYColor.inset, in: .circle)
            }
            Button(action: onReset) {
                HStack(spacing: 3.5) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("回到每日一言")
                        .font(.yy(size: 10.5, weight: .medium))
                }
                .foregroundStyle(hoveringReset ? YYColor.t1 : YYColor.t3)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hoveringReset = $0 }
            .padding(.trailing, 42)
            .help(Text("切换回每日一言"))
            .accessibilityLabel(Text("回到每日一言"))
        }
        .padding(.horizontal, 10)
    }
}

// MARK: - A voice

/// A voice's own colours: a pale ground and a dark letter, picked from its id so it keeps them.
enum VoiceColors {
    private static let pairs: [(YYRGBA, YYRGBA)] = [
        (YYRGBA(235, 221, 200), YYRGBA(107, 78, 51)), (YYRGBA(220, 229, 219), YYRGBA(52, 80, 63)),
        (YYRGBA(242, 230, 191), YYRGBA(110, 90, 30)), (YYRGBA(222, 218, 234), YYRGBA(62, 58, 90)),
        (YYRGBA(237, 210, 195), YYRGBA(122, 58, 36)), (YYRGBA(214, 220, 228), YYRGBA(47, 58, 74)),
        (YYRGBA(221, 217, 210), YYRGBA(60, 58, 54)), (YYRGBA(246, 221, 211), YYRGBA(139, 59, 42)),
    ]

    static func of(_ id: String) -> (ground: Color, ink: Color) {
        let n = id.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value }
        let p = pairs[Int(n % UInt32(pairs.count))]
        return (Color(yy: p.0), Color(yy: p.1))
    }
}

/// Its first letter on its own colour.
struct VoiceAvatar: View {
    let voice: any Voice
    var size: CGFloat = 34
    var pinned = false

    var body: some View {
        let c = VoiceColors.of(voice.id)
        let first = String(voice.name.prefix(1))
        let latin = first.unicodeScalars.first.map { $0.isASCII } ?? false
        Text(first)
            .font(latin ? .custom("Iowan Old Style", size: size * 0.42).weight(.semibold) : .custom("Songti SC", size: size * 0.42).weight(.semibold))
            .foregroundStyle(c.ink)
            .frame(width: size, height: size)
            .background(c.ground, in: .circle)
            .overlay(Circle().strokeBorder(.black.opacity(0.06), lineWidth: 0.5))
            .background { if pinned { Circle().fill(YYColor.card).padding(-2) } }
            .overlay(alignment: .bottomTrailing) {
                if pinned {
                    let compact = size <= 24
                    PinGlyph(size: compact ? 6.5 : 8, badge: true).foregroundStyle(YYColor.t1)
                        .frame(width: compact ? 12 : 15, height: compact ? 12 : 15)
                        .background(YYColor.card, in: .circle)
                        .overlay(Circle().strokeBorder(YYColor.line, lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.1), radius: 1, y: 1)
                        .offset(x: compact ? 2.5 : 4, y: compact ? 2.5 : 4)
                }
            }
    }
}

/// A voice message: ▶, a little wave, the seconds; lit from the left while it plays. Dark for the
/// one reading, as your own bubble is.
struct VoiceBubble: View {
    #if os(macOS)
    static let widest = 240
    #else
    /// A phone's column leaves room beside it for the dot and 选择.
    static let widest = 180
    #endif
    let voice: any Voice
    let text: String
    var dark = false
    var height: CGFloat = 36
    /// The one being listened to in the list: raised a little.
    var lifted = false
    /// At most this wide, where the row has other things to fit.
    var widest: Int = VoiceBubble.widest
    @AppStorage("player.rate") private var rate = 1.0
    private var state: PreviewState { .shared }

    var body: some View {
        let playing = state.voiceID == voice.id
        let secs = Self.seconds(text, rate: rate)
        let mini = height <= 26
        let bars = mini
            ? min(8, max(5, (widest - 64) / 4))
            : min(24, 8 + secs * 2, max(4, (widest - 94) / 4))
        let bubbleWidth = mini
            ? CGFloat(min(widest, 56 + bars * 4 + 22))
            : CGFloat(min(widest, 66 + bars * 4 + 28))
        let corner = min(14, height / 2)
        Button {
            ListeningFocus.shared.listen(voice, text: text)
        } label: {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !playing)) { t in
                let p = playing ? state.progress(at: t.date) : nil
                HStack(spacing: mini ? 5.5 : 8) {
                    PlayGlyph(playing: playing, size: mini ? 6.5 : 8)
                        .foregroundStyle(dark ? YYColor.card : YYColor.t1)
                        .frame(width: mini ? 18 : 22, height: mini ? 18 : 22)
                        .background(dark ? Color.white.opacity(0.16) : YYColor.inset, in: .circle)
                    // Played so far: its bars darken, as a voice message's do; the bubble stays as it is.
                    Wave(
                        seed: voice.id,
                        bars: bars,
                        ink: dark ? YYColor.card.opacity(0.5) : YYColor.t3.opacity(0.6),
                        played: p,
                        playedInk: dark ? YYColor.card : YYColor.t1,
                        tallest: mini ? 11 : 14,
                        barWidth: mini ? 1.8 : 2,
                        barSpacing: mini ? 1.8 : 2
                    )
                    Spacer(minLength: 0)
                    Text("\(secs)″")
                        .font(.yy(size: mini ? 10.5 : 11).monospacedDigit())
                        .foregroundStyle(dark ? YYColor.card.opacity(0.6) : YYColor.t3)
                }
                .padding(.leading, mini ? 3 : (height < 28 ? 3 : 5))
                .padding(.trailing, mini ? 8 : (height < 28 ? 9 : 12))
                .frame(width: bubbleWidth, height: height)
                .background(dark ? YYColor.t1 : YYColor.card)
                .clipShape(.rect(cornerRadius: corner))
                // The one listened to: its hairline a shade darker, not lifted on a shadow.
                .ring(dark ? .clear : (lifted ? YYColor.t3.opacity(0.7) : YYColor.line), radius: corner)
                .shadow(color: dark ? .clear : Color(yy: YYRGBA(51, 46, 41, 0.05)), radius: 1, y: 1)
                .animation(.easeOut(duration: 0.15), value: lifted)
                .overlay {
                    if playing && p == nil { Shimmer().clipShape(.rect(cornerRadius: corner)) }
                }
            }
            .contentShape(.rect(cornerRadius: corner))
        }
        .buttonStyle(.plain)
        .help(Text(playing ? "停止" : "听\(voice.name)念"))
        .accessibilityLabel(Text("\(voice.name)，\(secs) 秒"))
    }

    /// About how long the line takes at this speed.
    static func seconds(_ text: String, rate: Double) -> Int {
        let latin = text.unicodeScalars.filter(\.isASCII).count > text.count / 2
        let r = rate == 0 ? 1 : rate
        return max(2, Int((Double(text.count) * (latin ? 0.07 : 0.2) / r).rounded()))
    }
}

/// Bar heights for a voice, the same every time.
private func waveHeights(seed: String, bars: Int, tallest: Double, taper: Double) -> [CGFloat] {
    var x = seed.unicodeScalars.reduce(UInt32(17)) { ($0 &* 31) &+ $1.value } % 233_280
    return (0 ..< bars).map { i in
        x = (x &* 9301 &+ 49297) % 233_280
        let k = pow(sin(Double.pi * (Double(i) + 0.5) / Double(bars)), taper) * (0.3 + 0.7 * Double(x) / 233_280)
        return max(3, tallest * k)
    }
}

/// Little bars.
private struct Wave: View {
    let seed: String
    let bars: Int
    let ink: Color
    /// How much has been heard, 0…1; nil when it isn't playing.
    var played: Double?
    var playedInk: Color = YYColor.t1
    var tallest: Double = 14
    var barWidth: CGFloat = 2
    var barSpacing: CGFloat = 2

    var body: some View {
        let heights = waveHeights(seed: seed, bars: bars, tallest: tallest, taper: 0.5)
        let heard = Int(((played ?? 0) * Double(bars)).rounded(.down))
        return HStack(spacing: barSpacing) {
            ForEach(Array(heights.enumerated()), id: \.offset) { i, h in
                RoundedRectangle(cornerRadius: barWidth / 2)
                    .fill(i < heard ? playedInk : ink)
                    .frame(width: barWidth, height: h)
            }
        }
        .frame(height: tallest)
    }
}

/// While a cloud voice is being fetched: a light passing over the bubble.
private struct Shimmer: View {
    var body: some View {
        TimelineView(.animation(paused: YYMotion.reduce)) { t in
            let phase = t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.1) / 1.1
            GeometryReader { g in
                LinearGradient(colors: [.clear, .white.opacity(0.5), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: g.size.width)
                    .offset(x: (phase * 2 - 1) * g.size.width)
            }
        }
        .allowsHitTesting(false)
    }
}

/// 选择: white, a hairline, a pin; once chosen, green ✓ 已选择.
struct ChooseButton: View {
    let chosen: Bool
    var small = false
    var voiceName: String? = nil
    let action: () -> Void
    @State private var hovering = false

    private var accessibilityTitle: String {
        if let voiceName, !voiceName.isEmpty {
            return chosen ? String(localized: "已选择 \(voiceName)") : String(localized: "选择 \(voiceName)")
        }
        return chosen ? String(localized: "已选择") : String(localized: "选择")
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if chosen {
                    SVGShape(d: VoiceGlyph.tick, box: 12).stroke(lineWidth: 2.6).frame(width: 10, height: 10)
                } else {
                    PinGlyph(size: 11)
                }
                Text(chosen ? "已选择" : "选择")
            }
            .font(.yy(size: small ? 11.5 : 12, weight: chosen ? .semibold : .medium))
            .foregroundStyle(chosen ? YYColor.ok : YYColor.t1)
            .padding(.leading, small ? 9 : 10).padding(.trailing, small ? 11 : 13)
            .frame(height: small ? 26 : 28)
            .background(chosen ? YYColor.ok.opacity(0.11) : YYColor.card, in: .capsule)
            // The voice bubbles' own hairline and light shadow, so it sits with them.
            .ring(chosen ? .clear : (hovering ? YYColor.t3 : YYColor.line), radius: small ? 13 : 14)
            .shadow(color: chosen ? .clear : Color(yy: YYRGBA(51, 46, 41, 0.05)), radius: 1, y: 1)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        // Not .disabled: that would pale the green it's meant to show.
        .allowsHitTesting(!chosen)
        .onHover { hovering = $0 }
        .accessibilityLabel(accessibilityTitle)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// One voice in the list: avatar and bubble on one line, its name and a line above; 选择 beside
/// the bubble on hover.
private struct VoiceMessage: View {
    let voice: any Voice
    let book: VoiceBook
    var onDetail: (() -> Void)? = nil
    @State private var hovering = false
    private var focus: ListeningFocus { .shared }

    var body: some View {
        let open = hovering || focus.listening == voice.id
        let miliVoice = voice as? MiliVoice
        let miliUninstalled = (miliVoice != nil) && !MiliModel.isInstalled
        let pokkaVoice = voice as? PokkaVoice
        let pokkaTier = pokkaVoice.map { PokkaModel.requiredTier(for: $0.spec) } ?? PokkaModel.preferredTier
        let pokkaUninstalled: Bool = {
            guard let pv = pokkaVoice else { return false }
            guard let dataDir = LiveVoiceModel.context?.dataDir else { return !PokkaModel.isAnyInstalled }
            return !PokkaModel.isVoiceInstalled(pv.spec, in: dataDir)
        }()
        let kokoroUninstalled = (voice is KokoroVoice) && !KokoroModel.isInstalled
        let neuTtsUninstalled = (voice is NeuTtsVoice) && !NeuTtsModel.isInstalled
        let modelUninstalled = miliUninstalled || pokkaUninstalled || kokoroUninstalled || neuTtsUninstalled
        let miliPhase = MiliDownload.shared.phase
        let pokkaPhase = PokkaDownload.shared.phase(for: pokkaTier)
        let phase = KokoroDownload.shared.phase
        let neuPhase = NeuTtsDownload.shared.phase
        let isQueued = (miliUninstalled && MiliDownload.shared.pendingVoice[book.key] == voice.id)
            || (pokkaUninstalled && PokkaDownload.shared.pendingVoice[book.key] == voice.id)
            || (kokoroUninstalled && KokoroDownload.shared.pendingVoice[book.key] == voice.id)
            || (neuTtsUninstalled && NeuTtsDownload.shared.pendingVoice[book.key] == voice.id)
        let failedHere = PreviewState.shared.failedID == voice.id
        HStack(alignment: .bottom, spacing: 10) {
            VoiceAvatar(voice: voice).padding(.bottom, 1)
                .opacity(modelUninstalled ? 0.72 : 1)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(voice.name).font(.yy(size: 12.5, weight: .medium)).foregroundStyle(YYColor.t1)
                    if let mili = miliVoice {
                        if mili.spec.narrator {
                            Text("默认旁白").font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                        }
                        if !mili.summaryLine.isEmpty {
                            Text("· " + mili.summaryLine).font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                        }
                    } else if let pokka = pokkaVoice {
                        if pokka.spec.narrator {
                            Text("默认旁白").font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                        }
                        if !pokka.summaryLine.isEmpty {
                            Text("· " + pokka.summaryLine).font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                        }
                    } else if let neu = voice as? NeuTtsVoice {
                        if neu.spec.narrator {
                            Text("默认旁白").font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                        }
                        Text("· " + neu.summaryLine).font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                    } else if let kokoro = voice as? KokoroVoice {
                        if kokoro.isDefaultNarrator {
                            Text("默认旁白").font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                        }
                        Text("· " + kokoro.summaryLine).font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                    } else if let cardVoice = voice as? CardVoice {
                        if cardVoice.card.narrator {
                            Text("旁白").font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                        }
                        if !cardVoice.summaryLine.isEmpty {
                            Text("· " + cardVoice.summaryLine).font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                        }
                    } else if let sys = voice as? SystemVoice {
                        if let q = sys.qualityName {
                            Text(q)
                                .font(.yy(size: 10.5))
                                .foregroundStyle(YYColor.t3)
                        }
                    } else if let q = voice.qualityName, !(voice is CloudVoice) {
                        Text(q).font(.yy(size: 11)).foregroundStyle(YYColor.t3)
                    }
                }
                .lineLimit(1)
                .frame(height: 18)
                .padding(.leading, 2)
                HStack(spacing: 8) {
                    if modelUninstalled {
                        let neuRuntimeMissing = neuTtsUninstalled && !NeuTtsDownload.shared.runtimeAvailable
                        let dlFraction: Double? = {
                            if miliUninstalled, case .downloading(let f) = miliPhase { return f }
                            if pokkaUninstalled, case .downloading(let f) = pokkaPhase { return f }
                            if neuTtsUninstalled, case .downloading(let f) = neuPhase { return f }
                            if kokoroUninstalled, case .downloading(let f) = phase { return f }
                            return nil
                        }()
                        let pausedFraction: Double? = {
                            if miliUninstalled, case .paused(let f) = miliPhase { return f }
                            if pokkaUninstalled, case .paused(let f) = pokkaPhase { return f }
                            if neuTtsUninstalled, case .paused(let f) = neuPhase { return f }
                            if kokoroUninstalled, case .paused(let f) = phase { return f }
                            return nil
                        }()
                        let dlFailed = (miliUninstalled && miliPhase == .failed)
                            || (pokkaUninstalled && pokkaPhase == .failed)
                            || (neuTtsUninstalled && neuPhase == .failed)
                            || (kokoroUninstalled && phase == .failed)
                        Button {
                            guard !neuRuntimeMissing else { return }
                            focus.listen(voice, text: focus.line(book))
                        } label: {
                            HStack(spacing: 7) {
                                if neuRuntimeMissing {
                                    Image(systemName: "cpu")
                                        .font(.yy(size: 12, weight: .semibold))
                                        .foregroundStyle(YYColor.t3)
                                    Text("待内置 NeuTTS 原生引擎后可试听")
                                        .font(.yy(size: 11.5, weight: .medium))
                                        .foregroundStyle(YYColor.t3)
                                } else if let frac = dlFraction {
                                    ZStack {
                                        Circle()
                                            .stroke(YYColor.line, lineWidth: 1.5)
                                        Circle()
                                            .trim(from: 0, to: max(0.08, min(1, frac)))
                                            .stroke(isQueued ? YYTint.standard.accent : YYColor.t2,
                                                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                                            .rotationEffect(.degrees(-90))
                                    }
                                    .frame(width: 12, height: 12)
                                    Text(isQueued
                                        ? String(localized: "下载中 \(Int((frac * 100).rounded()))% · 下载完成后自动启用")
                                        : String(localized: "下载中 \(Int((frac * 100).rounded()))% · 点此预约选用"))
                                        .font(.yy(size: 11.5, weight: isQueued ? .semibold : .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(isQueued ? YYTint.standard.accent : YYColor.t2)
                                } else if let frac = pausedFraction {
                                    Image(systemName: "play.circle")
                                        .font(.yy(size: 12, weight: .semibold))
                                        .foregroundStyle(YYTint.standard.accent)
                                    Text("已暂停 \(Int((frac * 100).rounded()))% · 点此继续下载")
                                        .font(.yy(size: 11.5, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(YYColor.t2)
                                } else if dlFailed {
                                    Image(systemName: "arrow.clockwise.circle")
                                        .font(.yy(size: 12, weight: .semibold))
                                        .foregroundStyle(YYColor.danger)
                                    Text("下载中断 · 点此继续下载")
                                        .font(.yy(size: 11.5, weight: .medium))
                                        .foregroundStyle(YYColor.danger)
                                } else {
                                    Image(systemName: "arrow.down.circle")
                                        .font(.yy(size: 12, weight: .semibold))
                                        .foregroundStyle(YYTint.standard.accent)
                                    Text("需先下载离线语音包 · 点此下载")
                                        .font(.yy(size: 11.5, weight: .medium))
                                        .foregroundStyle(YYColor.t2)
                                }
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .background(YYColor.card, in: .rect(cornerRadius: 14))
                            .ring(isQueued ? YYTint.standard.accent.opacity(0.6) : YYColor.line, radius: 14)
                        }
                        .buttonStyle(.plain)
                    } else {
                        VoiceBubble(voice: voice, text: focus.line(book), lifted: focus.listening == voice.id)
                        if !focus.heard.contains(voice.id) {
                            Circle().fill(Color(yy: YYRGBA(229, 72, 59))).frame(width: 6, height: 6)
                        }
                        ChooseButton(chosen: false, small: true, voiceName: voice.name) { focus.pick(voice, book: book) }
                            .padding(.leading, 4)
                            .opacity(open ? 1 : 0)
                            .allowsHitTesting(open)
                            .accessibilityHidden(!open)
                            .animation(YYMotion.quick, value: open)
                        if let onDetail {
                            Button(action: onDetail) {
                                Image(systemName: "ellipsis")
                                    .font(.yy(size: 11, weight: .semibold))
                                    .foregroundStyle(YYColor.t2)
                                    .frame(width: 26, height: 26)
                                    .background(YYColor.card, in: .circle)
                                    .ring(YYColor.line, radius: 13)
                            }
                            .buttonStyle(.plain)
                            .opacity(open ? 1 : 0)
                            .allowsHitTesting(open)
                            .accessibilityHidden(!open)
                            .help(Text("管理克隆声音"))
                            .accessibilityLabel(Text("管理克隆声音"))
                        }
                    }
                }
                if failedHere {
                    Text(PreviewState.shared.failedMessage ?? String(localized: "试听暂不可用，请检查网络或稍后再试"))
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.danger)
                        .lineLimit(2)
                        .padding(.leading, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onTapGesture { focus.listen(voice, text: focus.line(book)) }
        .modifier(VoiceRowAccessibilityActions(
            canChoose: !modelUninstalled,
            voiceName: voice.name,
            onChoose: { focus.pick(voice, book: book) },
            onDetail: onDetail
        ))
    }
}

private struct VoiceRowAccessibilityActions: ViewModifier {
    let canChoose: Bool
    let voiceName: String
    let onChoose: () -> Void
    let onDetail: (() -> Void)?

    @ViewBuilder func body(content: Content) -> some View {
        if canChoose {
            if let onDetail {
                content
                    .accessibilityAction(named: Text("选择 \(voiceName)"), onChoose)
                    .accessibilityAction(named: Text("管理克隆声音"), onDetail)
            } else {
                content
                    .accessibilityAction(named: Text("选择 \(voiceName)"), onChoose)
            }
        } else {
            content
        }
    }
}

#if os(macOS)
/// Compact mini edition of `PinnedVoice` tucked on the right of 中文书/英文书 on macOS:
/// exact same warm signature card + pinned mini avatar + crisp light mini `VoiceBubble` + pin,
/// without taking a full extra row above the quote card.
private struct PinnedVoiceMini: View {
    let voice: any Voice
    let book: VoiceBook
    let elsewhere: Bool
    @Environment(\.colorScheme) private var scheme
    private var focus: ListeningFocus { .shared }

    var body: some View {
        let c = VoiceColors.of(voice.id)
        HStack(spacing: 6) {
            VoiceAvatar(voice: voice, size: 22, pinned: true)
            Text(voice.name)
                .font(.yy(size: 12, weight: .semibold))
                .foregroundStyle(YYColor.t1)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 24)
            VoiceBubble(voice: voice, text: focus.line(book), dark: false, height: 24, widest: 104)
                .fixedSize()
            PinGlyph(size: 10.5)
                .foregroundStyle(scheme == .dark ? YYColor.t2 : c.ink.yyMix(with: YYColor.t2, by: 0.2))
                .padding(.leading, 1)
        }
        .padding(.leading, 6)
        .padding(.trailing, 9)
        .frame(height: 34)
        .background(scheme == .dark ? c.ground.opacity(0.12) : c.ground.opacity(0.28), in: .rect(cornerRadius: 12))
        .background(YYColor.card, in: .rect(cornerRadius: 12))
        .ring(scheme == .dark ? YYColor.line : c.ink.opacity(0.14), radius: 12)
        .spreadShadow(scheme == .dark ? .clear : Color(yy: YYRGBA(51, 46, 41, 0.14)), y: 3, blur: 10, spread: 4, radius: 12)
        .contentShape(.rect(cornerRadius: 12))
        .onTapGesture { focus.listen(voice, text: focus.line(book)) }
        .id(voice.id)
        .transition(.opacity)
        .help(Text(elsewhere
            ? String(localized: "当前固定念你的\(book.title)（\(VoiceSource.of(voice).title)）· 点击试听")
            : String(localized: "当前固定念你的\(book.title) · 点击试听")))
        .accessibilityLabel(Text(String(localized: "念你的\(book.title)：\(voice.name)")))
    }
}
#endif

/// The one reading this kind of book, pinned at the top: a refined warm card of its own colour,
/// paired with a light compact mini `VoiceBubble` matching the voice messages below.
private struct PinnedVoice: View {
    let voice: any Voice
    let book: VoiceBook

    private var pinWords: String {
        elsewhere ? String(localized: "念你的\(book.title) · \(VoiceSource.of(voice).title)") : String(localized: "念你的\(book.title)")
    }
    /// It comes from another source than the one open.
    let elsewhere: Bool
    @Environment(\.colorScheme) private var scheme
    private var focus: ListeningFocus { .shared }

    var body: some View {
        let c = VoiceColors.of(voice.id)
        let failedHere = PreviewState.shared.failedID == voice.id
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                VoiceAvatar(voice: voice, size: 26, pinned: true)
                Text(voice.name)
                    .font(.yy(size: 12.5, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                    .padding(.trailing, 2)
                    .layoutPriority(1)
                #if os(macOS)
                VoiceBubble(voice: voice, text: focus.line(book), dark: false, height: 28, widest: 132)
                #else
                // Shorter on a phone, so 念你的中文书 fits beside it.
                VoiceBubble(voice: voice, text: focus.line(book), dark: false, height: 28, widest: 112)
                #endif
                Spacer(minLength: 8)
                // 念你的中文书 with a pin big enough to read as one; on a narrow width, the pin alone.
                ViewThatFits(in: .horizontal) {
                    Label(pinWords, systemImage: "pin.fill").labelStyle(PinLabelStyle(size: 11.5)).fixedSize()
                    PinGlyph(size: 13)
                }
                .accessibilityLabel(Text("念你的\(book.title)"))
                .font(.yy(size: 11, weight: .medium))
                .foregroundStyle(scheme == .dark ? YYColor.t2 : c.ink.yyMix(with: YYColor.t2, by: 0.2))
                .lineLimit(1)
            }
            .frame(minHeight: 40)
            if failedHere {
                Text(PreviewState.shared.failedMessage ?? String(localized: "试听暂不可用，请检查网络或稍后再试"))
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.danger)
                    .lineLimit(2)
                    .padding(.leading, 34)
                    .padding(.bottom, 6)
            }
        }
        .padding(.leading, 9).padding(.trailing, 11)
        .background(scheme == .dark ? c.ground.opacity(0.12) : c.ground.opacity(0.28), in: .rect(cornerRadius: 12))
        .background(YYColor.card, in: .rect(cornerRadius: 12))
        .ring(scheme == .dark ? YYColor.line : c.ink.opacity(0.14), radius: 12)
        .spreadShadow(scheme == .dark ? .clear : Color(yy: YYRGBA(51, 46, 41, 0.16)), y: 4, blur: 12, spread: 5, radius: 12)
        .id(voice.id)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// A square that lights on hover: ‹ and ⚙.
/// Back one page: the arrow alone, its square only under the pointer. 朗读's, and 播客's pages'.
struct SquareBackButton: View {
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            SVGShape(d: VoiceGlyph.back, box: 8)
                .stroke(YYColor.t2, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                .frame(width: 8, height: 12)
                .frame(width: 28, height: 28).contentShape(.rect)
        }
        .buttonStyle(HoverSquareStyle())
        .help(help)
        .accessibilityLabel(help)
    }
}

struct HoverSquareStyle: ButtonStyle {
    var on = false
    func makeBody(configuration: Configuration) -> some View { Square(configuration: configuration, on: on) }

    private struct Square: View {
        let configuration: Configuration
        let on: Bool
        @State private var hovering = false
        var body: some View {
            configuration.label
                .background(YYColor.inset.opacity(on || hovering ? 1 : 0), in: .rect(cornerRadius: 8))
                .opacity(configuration.isPressed ? 0.7 : 1)
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - The right column

/// 朗读's right column when no service is open: what was just changed (换回), then the voice last
/// listened to, or the one reading, as a card: its voice, its line, where it's from, 选择.
struct ListeningVoiceCard: View {
    private var focus: ListeningFocus { .shared }
    private var log: SettingsLog { .shared }

    var body: some View {
        let _ = focus.tick
        let book = focus.book
        let current = book.current
        let voice = focus.listening.flatMap(Voices.find).flatMap { $0.speaks(book.rawValue) ? $0 : nil } ?? current
        VStack(alignment: .leading, spacing: 10) {
            if let last = log.entries.first, last.undone != true, case .defaults(let key, _)? = last.undo, key == book.key,
               Date.now.timeIntervalSince(last.date) < 600 {
                HStack(spacing: 8) {
                    Text("已将 \(last.from) 切换为 \(last.to)").font(.yy(size: 11)).foregroundStyle(YYColor.t3).lineLimit(1)
                    Spacer(minLength: 4)
                    UndoButton { log.undo(last); focus.tick &+= 1 }
                }
            }
            if let voice {
                let chosen = voice.id == current?.id
                Text(chosen ? "在念你的\(book.title)" : "正在听")
                    .font(.yy(size: 11.5, weight: .semibold)).foregroundStyle(YYColor.t2)
                    .frame(height: 16.7).padding(.top, 4).padding(.bottom, -4).padding(.leading, 4)
                HStack(spacing: 10) {
                    VoiceAvatar(voice: voice)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(voice.name).font(.yy(size: 14, weight: .semibold)).foregroundStyle(YYColor.t1).lineLimit(1)
                        Text(VoiceSource.of(voice).title).font(.yy(size: 11)).foregroundStyle(YYColor.t3).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    ChooseButton(chosen: chosen, voiceName: voice.name) { focus.pick(voice, book: book) }
                    .fixedSize()
                }
                .frame(minHeight: 38.2)
                PanelCard { VoicePlayer(voice: voice, text: focus.line(book), whole: chosen || focus.heard.contains(voice.id)) }
                PanelCard {
                    PanelRow { Text("来自") } trailing: {
                        let extra: String? = if voice is CloudVoice || voice is KokoroVoice || voice is NeuTtsVoice || voice is PokkaVoice || voice is MiliVoice {
                            nil
                        } else if voice is PokkaClonedVoice || voice is NeuTtsClonedVoice {
                            String(localized: "本地克隆")
                        } else if let sys = voice as? SystemVoice {
                            sys.qualityName
                        } else {
                            voice.qualityName
                        }
                        Text([VoiceSource.of(voice).title, extra].compactMap { $0 }.joined(separator: " · "))
                            .font(.yy(size: 12)).foregroundStyle(YYColor.t2)
                    }
                    PanelRow { Text("费用") } trailing: {
                        Text(Self.cost(voice)).font(.yy(size: 12)).foregroundStyle(YYColor.t2)
                    }
                }
            } else {
                PanelHint(String(localized: "这台 Mac 上没有这种语言的声音"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    private static func cost(_ v: any Voice) -> String {
        guard let c = v as? CloudVoice else { return String(localized: "免费 · 不联网") }
        switch c.provider {
        case .edge: return String(localized: "免密钥免费 · 微软 Edge 神经语音")
        case .free: return String(localized: "免密钥免费 · 百度在线语音")
        case .volcengine: return String(localized: "按字符计费 · 由你的火山引擎账号结算")
        case .fish: return String(localized: "按字符计费 · 由你的 Fish Audio 账号结算")
        case .xiaomi: return String(localized: "限时免费 · 小米开放平台")
        case .moss: return String(localized: "高性价比按量计费 · MOSS 开放平台")
        case .siliconflow: return String(localized: "按量计费 · 由你的硅基流动账号结算")
        case .dashscope: return String(localized: "约 0.1 元/千字 · 由你的百炼账号结算")
        case .minimax: return String(localized: "按字符计费 · 由你的 MiniMax 账号结算")
        case .gemini: return String(localized: "按量计费 · 由你的 Google AI Studio 账号结算")
        case .openai: return String(localized: "按字数 · 由你的 OpenAI 账号结算")
        case .azure: return String(localized: "每月 50 万字免费")
        case .elevenlabs: return String(localized: "按字数 · 由你的账号结算")
        case .deepgram: return String(localized: "按字符计费 · 注册含免费额度")
        case .voicestudio, .voicebox, .mlxaudio, .speaches, .local: return String(localized: "本地免费 · 不出局域网")
        }
    }
}

/// Clean centered section divider for offline voice groups (`NeuTTS` / `Kokoro`): keeps the
/// calm `DayLine` look (users click any voice bubble to download), only surfacing a quiet inline
/// cancel link while an active NeuTTS download is in flight.
private struct OfflineSectionHeader: View {
    let source: VoiceSource
    let title: String

    var body: some View {
        let miliDl = MiliDownload.shared
        let pokkaDl = PokkaDownload.shared
        let neuDl = NeuTtsDownload.shared
        let kokoroDl = KokoroDownload.shared
        Group {
            if source == .mili, !MiliModel.isInstalled {
                if case .downloading(let frac) = miliDl.phase {
                    HStack(spacing: 8) {
                        Text("正在下载米粒离线语音 \(Int((frac * 100).rounded()))%")
                            .font(.yy(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                        Button("暂停") { miliDl.pause() }
                            .font(.yy(size: 10.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                } else if case .paused(let frac) = miliDl.phase {
                    HStack(spacing: 8) {
                        Text("已暂停下载米粒离线语音 \(Int((frac * 100).rounded()))%")
                            .font(.yy(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                        Button("继续") { miliDl.start() }
                            .font(.yy(size: 10.5, weight: .semibold))
                            .foregroundStyle(YYTint.standard.accent)
                            .buttonStyle(.plain)
                        Button("取消") { miliDl.cancel() }
                            .font(.yy(size: 10.5, weight: .medium))
                            .foregroundStyle(YYColor.t3)
                            .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                } else {
                    DayLine(title: String(localized: "米粒 v0.3.1 · 中英双语离线 · 约 \(MiliModel.totalMegabytesLabel)"))
                }
            } else if source == .pokka, !PokkaModel.isAnyInstalled {
                let tier = pokkaDl.preferredTier
                let mb = PokkaModel.megabytes(for: tier)
                let pPhase = pokkaDl.phase(for: tier)
                if case .downloading(let frac) = pPhase {
                    HStack(spacing: 8) {
                        Text("正在下载 Pokka 离线语音 \(Int((frac * 100).rounded()))%")
                            .font(.yy(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                        Button("暂停") { pokkaDl.pause(tier: tier) }
                            .font(.yy(size: 10.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                } else if case .paused(let frac) = pPhase {
                    HStack(spacing: 8) {
                        Text("已暂停下载 Pokka 离线语音 \(Int((frac * 100).rounded()))%")
                            .font(.yy(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                        Button("继续") { pokkaDl.start(tier: tier) }
                            .font(.yy(size: 10.5, weight: .semibold))
                            .foregroundStyle(YYTint.standard.accent)
                            .buttonStyle(.plain)
                        Button("取消") { pokkaDl.cancel(tier: tier) }
                            .font(.yy(size: 10.5, weight: .medium))
                            .foregroundStyle(YYColor.t3)
                            .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                } else {
                    DayLine(title: String(localized: "Pokka 1.1 · \(tier == .standard ? 25 : 15) 语离线 · 约 \(mb) MB"))
                }
            } else if source == .neutts, !NeuTtsModel.isInstalled {
                if case .downloading(let frac) = neuDl.phase {
                    HStack(spacing: 8) {
                        Text("正在下载 NeuTTS 离线语音 \(Int((frac * 100).rounded()))%")
                            .font(.yy(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                        Button("暂停") { neuDl.pause() }
                            .font(.yy(size: 10.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                } else if case .paused(let frac) = neuDl.phase {
                    HStack(spacing: 8) {
                        Text("已暂停下载 NeuTTS 离线语音 \(Int((frac * 100).rounded()))%")
                            .font(.yy(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                        Button("继续") { neuDl.start() }
                            .font(.yy(size: 10.5, weight: .semibold))
                            .foregroundStyle(YYTint.standard.accent)
                            .buttonStyle(.plain)
                        Button("取消") { neuDl.cancel() }
                            .font(.yy(size: 10.5, weight: .medium))
                            .foregroundStyle(YYColor.t3)
                            .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                } else {
                    DayLine(title: String(localized: "NeuTTS Mini 1 · 9 语离线 · 约 \(NeuTtsModel.totalMegabytes) MB"))
                }
            } else if source == .kokoro, !KokoroModel.isInstalled {
                if case .downloading(let frac) = kokoroDl.phase {
                    HStack(spacing: 8) {
                        Text("正在下载 Kokoro 离线语音 \(Int((frac * 100).rounded()))%")
                            .font(.yy(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                        Button("暂停") { kokoroDl.pause() }
                            .font(.yy(size: 10.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                } else if case .paused(let frac) = kokoroDl.phase {
                    HStack(spacing: 8) {
                        Text("已暂停下载 Kokoro 离线语音 \(Int((frac * 100).rounded()))%")
                            .font(.yy(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                        Button("继续") { kokoroDl.start() }
                            .font(.yy(size: 10.5, weight: .semibold))
                            .foregroundStyle(YYTint.standard.accent)
                            .buttonStyle(.plain)
                        Button("取消") { kokoroDl.cancel() }
                            .font(.yy(size: 10.5, weight: .medium))
                            .foregroundStyle(YYColor.t3)
                            .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                } else {
                    DayLine(title: String(localized: "Kokoro 本机离线 · 约 \(KokoroModel.totalMegabytes) MB"))
                }
            } else {
                DayLine(title: title)
            }
        }
        .animation(YYMotion.standard, value: miliDl.phase.kind)
        .animation(YYMotion.standard, value: neuDl.phase.kind)
        .animation(YYMotion.standard, value: kokoroDl.phase.kind)
    }
}

/// Crisp single white hairline capsule (`+ 克隆声音`) resting in the open bottom-right corner
/// above `VoiceComposer` on macOS (and inline on iOS), keeping 8s local voice cloning always
/// visible with zero top-row clutter and zero left-side encroachment.
private struct CloneVoicePillButton: View {
    var floating = false
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme
    private var focus: ListeningFocus { .shared }

    var body: some View {
        Button {
            focus.showingCloneSheet = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus")
                    .font(.yy(size: 10, weight: .semibold))
                Text("克隆声音")
                    .font(.yy(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(YYColor.t1)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(
                hovering ? YYColor.card.yyMix(with: YYColor.t1, by: 0.03) : YYColor.card,
                in: .capsule
            )
            .ring(YYColor.line, radius: 14)
            .shadow(
                color: floating && scheme != .dark ? Color(yy: YYRGBA(42, 43, 46, 0.06)) : .clear,
                radius: 4,
                y: 1.5
            )
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(YYMotion.quick, value: hovering)
        .help(Text("录制 8 秒人声，全程本地处理"))
        #if os(macOS)
        .settingsAnchor(.listeningCloneVoice)
        #endif
    }
}

/// The right column's player: ▶, a long wave lit red as it goes, and the line, each word darkening
/// as it's said. `whole`: already heard, so the line rests dark.
private struct VoicePlayer: View {
    let voice: any Voice
    let text: String
    let whole: Bool
    @AppStorage("player.rate") private var rate = 1.0
    private var state: PreviewState { .shared }
    private static let bars = 30

    var body: some View {
        let playing = state.voiceID == voice.id
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !playing)) { t in
            let p = playing ? state.progress(at: t.date) ?? 0 : 0
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button { ListeningFocus.shared.listen(voice, text: text) } label: {
                        PlayGlyph(playing: playing, size: 10, large: true)
                            .foregroundStyle(YYColor.card)
                            .frame(width: 30, height: 30).background(YYColor.t1, in: .circle).contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .help(Text(playing ? "停止" : "听\(voice.name)念"))
                    .accessibilityLabel(Text(playing ? "停止" : "听\(voice.name)念"))
                    HStack(spacing: 2) {
                        ForEach(Array(waveHeights(seed: voice.id, bars: Self.bars, tallest: 24, taper: 0.6).enumerated()), id: \.offset) { i, h in
                            RoundedRectangle(cornerRadius: 1)
                                .fill(playing && Double(i) / Double(Self.bars) < p ? YYColor.danger : YYColor.line)
                                .frame(maxWidth: .infinity).frame(height: h)
                        }
                    }
                    .frame(height: 26)
                    Text("\(VoiceBubble.seconds(text, rate: rate))″").font(.yy(size: 11).monospacedDigit()).foregroundStyle(YYColor.t3)
                        .frame(width: 24, alignment: .trailing)
                }
                Text(said(playing ? Int((p * Double(text.count)).rounded(.up)) : whole ? text.count : 0))
                    .font(.custom("Songti SC", size: 13)).lineSpacing(6.3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2).padding(.vertical, 3)
                if state.failedID == voice.id {
                    Text(state.failedMessage ?? String(localized: "试听暂不可用，请检查网络或稍后再试"))
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.danger)
                        .lineLimit(2)
                        .padding(.horizontal, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9).padding(.top, 9).padding(.bottom, 7)
        }
    }

    private func said(_ lit: Int) -> AttributedString {
        var a = AttributedString(text)
        a.foregroundColor = YYColor.t3
        let end = a.characters.index(a.startIndex, offsetBy: min(lit, a.characters.count))
        a[a.startIndex ..< end].foregroundColor = YYColor.t1
        return a
    }
}

/// ↶ 换回 ⌘Z, the same white capsule as 选择.
private struct UndoButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.uturn.backward").font(.system(size: 10, weight: .semibold))
                Text("撤销切换").font(.yy(size: 11.5, weight: .medium))
                Text("⌘Z").font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
            }
            .foregroundStyle(YYColor.t1)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(YYColor.card, in: .capsule)
            .ring(hovering ? YYColor.t3 : YYColor.line, radius: 13)
            .spreadShadow(Color(yy: YYRGBA(51, 46, 41, hovering ? 0.26 : 0.2)), y: hovering ? 3 : 2, blur: hovering ? 10 : 8, spread: 3, radius: 13)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

#if os(macOS)
private struct MacAsrSettingsSection: View {
    @AppStorage(CohereListener.enginePrefKey) private var engineRaw = AsrEnginePref.auto.rawValue
    @AppStorage(CohereListener.modelTierKey) private var tierRaw = AsrModelTier.nano.rawValue
    @AppStorage(CohereListener.cleanModeKey) private var cleanMode = true
    @AppStorage(CohereListener.diarizeEnabledKey) private var diarizeEnabled = true
    @State private var confirming: YYConfirm?

    private var engine: AsrEnginePref { AsrEnginePref(rawValue: engineRaw) ?? .auto }
    private var tier: AsrModelTier { AsrModelTier(rawValue: tierRaw) ?? .nano }

    var body: some View {
        let dl = CohereDownload.shared
        let runtimeOK = dl.runtimeAvailable
        VStack(alignment: .leading, spacing: 12) {
            SettingsHeading(String(localized: "离线语音识别"), note: String(localized: "用于播客边听边转、有声书跟读、语音记想法与外语跟读评分"))
                .padding(.bottom, -2)
            FlatCard {
                SettingsRow(String(localized: "识别引擎"), detail: engine.summary) {
                    let engineDetail: (AsrEnginePref) -> String = { choice in
                        switch choice {
                        case .auto: String(localized: "优先 Cohere 2.0")
                        case .cohere: String(localized: "14 语高精度")
                        case .system: String(localized: "本机内置")
                        }
                    }
                    YYPaperDropdown(
                        entries: AsrEnginePref.allCases.map { choice in
                            .option(
                                id: choice.rawValue,
                                title: choice.shortTitle,
                                detail: engineDetail(choice),
                                selected: choice == engine
                            ) {
                                engineRaw = choice.rawValue
                            }
                        },
                        align: .trailing,
                        minWidth: 204
                    ) {
                        YYPaperPickerLabel(title: engine.shortTitle, compact: true)
                    }
                }
                Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 9)
                SettingsRow(String(localized: "模型档位"), detail: tier.summary) {
                    let tierDetail: (AsrModelTier) -> String = { choice in
                        switch choice {
                        case .nano: "Nano · 319 MB"
                        case .full: "2.0 Full · 1.3 GB"
                        }
                    }
                    YYPaperDropdown(
                        entries: AsrModelTier.allCases.map { choice in
                            .option(
                                id: choice.rawValue,
                                title: choice.shortTitle,
                                detail: tierDetail(choice),
                                selected: choice == tier,
                                disabled: choice == .full && !AsrModelTier.fullSupportedOnDevice
                            ) {
                                tierRaw = choice.rawValue
                                CohereDownload.shared.refresh()
                            }
                        },
                        align: .trailing,
                        minWidth: 204
                    ) {
                        YYPaperPickerLabel(title: tier.shortTitle, compact: true)
                    }
                }
                Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 9)
                SettingsRow(String(localized: "去除语气词与重复（纯净转写）"), detail: String(localized: "播客字幕与语音想法默认开启；克隆质检与跟读评分自动保持原声逐字")) {
                    SettingsSwitch(isOn: $cleanMode)
                }
                Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 9)
                SettingsRow(tier == .full ? String(localized: "Cohere Transcribe 2.0 Full") : String(localized: "Cohere Transcribe 2.0 Nano"), detail: String(localized: "14 语通用离线语音识别模型 · 约 \(tier.totalMegabytes) MB（粤语自动回退系统识别）")) {
                    modelTrailing(phase: dl.phase(for: tier), runtimeOK: runtimeOK, mb: tier.totalMegabytes, onStart: { dl.start(tier: tier) }, onCancel: { dl.cancel(tier: tier) }, onRemove: { dl.remove(tier: tier) })
                }
                Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 9)
                SettingsRow(String(localized: "智能人声检测（过滤配乐）"), detail: String(localized: "约 1.2 MB · 自动跳过播客片头曲与背景音乐，减少误识别")) {
                    addonTrailing(phase: dl.vadPhase, sizeLabel: "1.2 MB", onStart: { dl.startVad() }, onCancel: { dl.cancelVad() }, onRemove: { dl.removeVad() })
                }
                Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 9)
                SettingsRow(String(localized: "播客自动区分主持人与嘉宾"), detail: String(localized: "自动区分最多 4 位说话人 · 约 \(CohereListener.diarizeMegabytes) MB")) {
                    HStack(spacing: 10) {
                        SettingsSwitch(isOn: $diarizeEnabled)
                        addonTrailing(phase: dl.diarizePhase, sizeLabel: "\(CohereListener.diarizeMegabytes) MB", onStart: { dl.startDiarize() }, onCancel: { dl.cancelDiarize() }, onRemove: { dl.removeDiarize() })
                    }
                    .fixedSize()
                }
            }
            .settingsAnchor(.listeningAsr, card: true)
            SettingsNote(String(localized: "播客转写优先输出当前播放位置的首屏字幕（约 3–5 秒可开始阅读），并在后台批处理补齐全文；支持 14 语离线跟读评分与语音记想法。"))
        }
        .onAppear { CohereDownload.shared.refresh() }
        .yyConfirm($confirming)
    }

    @ViewBuilder
    private func modelTrailing(
        phase: CohereDownload.Phase,
        runtimeOK: Bool,
        mb: Int,
        onStart: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) -> some View {
        switch phase {
        case .unsupported:
            SettingsPill(String(localized: "当前设备不支持"), tone: .quiet)
        case .downloading(let frac):
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text("\(Int((frac * 100).rounded()))%")
                    .font(.yy(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(YYColor.ok)
                Button(String(localized: "取消"), action: onCancel)
                    .controlSize(.small)
            }
            .fixedSize()
        case .ready:
            HStack(spacing: 8) {
                let backend = CohereDownload.shared.activeBackend
                let readyTitle = runtimeOK
                    ? (backend.map { String(localized: "已就绪 · \($0)") } ?? String(localized: "已就绪"))
                    : String(localized: "仅存储")
                SettingsPill(readyTitle, tone: runtimeOK ? .ok : .warn)
                Button(String(localized: "移除"), role: .destructive) {
                    confirming = YYConfirm(
                        title: String(localized: "移除离线语音识别模型？"),
                        message: String(localized: "已生成的播客字幕与有声书文字版不受影响；移除后可随时重新下载。"),
                        button: String(localized: "移除")
                    ) {
                        onRemove()
                    }
                }
                .controlSize(.small)
            }
            .fixedSize()
        case .failed:
            Button(String(localized: "重试下载"), action: onStart)
                .controlSize(.small)
                .fixedSize()
        case .idle:
            Button(String(localized: "下载（\(mb) MB）"), action: onStart)
                .controlSize(.small)
                .fixedSize()
        }
    }

    @ViewBuilder
    private func addonTrailing(
        phase: CohereDownload.Phase,
        sizeLabel: String,
        onStart: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) -> some View {
        switch phase {
        case .unsupported:
            SettingsPill(String(localized: "不支持"), tone: .quiet)
        case .downloading(let frac):
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("\(Int((frac * 100).rounded()))%")
                    .font(.yy(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(YYColor.ok)
                Button(String(localized: "取消"), action: onCancel)
                    .controlSize(.small)
            }
            .fixedSize()
        case .ready:
            HStack(spacing: 6) {
                SettingsPill(String(localized: "已就绪"), tone: .ok)
                Button(String(localized: "移除"), role: .destructive, action: onRemove)
                    .controlSize(.small)
            }
            .fixedSize()
        case .failed:
            Button(String(localized: "重试"), action: onStart)
                .controlSize(.small)
                .fixedSize()
        case .idle:
            Button(String(localized: "下载（\(sizeLabel)）"), action: onStart)
                .controlSize(.small)
                .fixedSize()
        }
    }
}
#endif
