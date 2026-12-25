import SwiftUI
import YuyueCore
#if os(macOS)
import AppKit
#endif

// MARK: - Shared Media Accent Palette (Crisp Pine-Mint matching 分角色 / 清透访谈录 / 纸边声丝)

enum ReaderMediaPalette {
    static func accent(for paper: YYPaper) -> Color {
        paper.isEink ? paper.ink : (paper.isDark ? Color(hex: "#7FD0B5") : Color(hex: "#246858"))
    }

    static func accentWash(for paper: YYPaper) -> Color {
        paper.isEink
            ? paper.ink.opacity(0.12)
            : (paper.isDark ? Color(hex: "#7FD0B5").opacity(0.18) : Color(hex: "#EAF4F0"))
    }

    static func accentBorder(for paper: YYPaper) -> Color {
        paper.isEink
            ? paper.ink
            : accent(for: paper).opacity(paper.isDark ? 0.36 : 0.30)
    }
}

// MARK: - Shared Reader Surface Appearance (Ebook / Audiobook / Podcast Unified)

/// Live reader typography & paper appearance shared across Audiobook and Podcast views so they
/// inherit the exact same `ReaderSettings`, custom papers (`Papers.shared`), `PaperAppearance`,
/// font shelf (`FontShelf.shared`), and E-Ink overrides as `ReaderModel`.
@MainActor @Observable
final class ReaderMediaAppearance {
    let core: YuyueCore
    private(set) var settings: ReaderSettings
    private(set) var einkOn: Bool
    @ObservationIgnored nonisolated(unsafe) private var observers: [any NSObjectProtocol] = []

    init(core: YuyueCore) {
        self.core = core
        self.settings = (try? core.readerSettings()) ?? .standard
        self.einkOn = EInk.on
        Papers.shared.load(core)

        let nc = NotificationCenter.default
        let reload: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reload()
            }
        }
        observers.append(nc.addObserver(forName: .readerSettingsChanged, object: nil, queue: .main, using: reload))
        observers.append(nc.addObserver(forName: .readHighlightChanged, object: nil, queue: .main, using: reload))
        observers.append(nc.addObserver(forName: Papers.changed, object: nil, queue: .main, using: reload))
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    func reload() {
        einkOn = EInk.on
        if let fresh = try? core.readerSettings() {
            settings = fresh
        }
    }

    func update(_ change: (inout ReaderSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        settings = next
        try? core.setReaderSettings(settings: next)
        NotificationCenter.default.post(name: .readerSettingsChanged, object: nil)
    }

    var resolvedPaper: PaperAppearance.Resolved {
        PaperAppearance.shared.resolve(settings)
    }

    var paper: YYPaper {
        einkOn ? EInk.paper : resolvedPaper.tokens
    }

    var bodyFontSize: CGFloat {
        CGFloat(min(max(settings.fontSize, 13), 30))
    }

    var fontWeight: SwiftUI.Font.Weight {
        TypesetCard.swiftWeight(settings.fontWeight)
    }

    func bodyFont(scale: CGFloat = 1.0) -> SwiftUI.Font {
        let size = max(12, bodyFontSize * scale)
        let id = FontShelf.id(of: settings)
        let base = FontShelf.shared.font(id, size: size)
        return fontWeight == .regular ? base : base.weight(fontWeight)
    }

    var lineSpacing: CGFloat {
        let mult = settings.lineHeight ?? paper.text.lineHeight
        return max(4, bodyFontSize * CGFloat(max(1.35, mult) - 1.0) * 0.72)
    }

    var paragraphSpacing: CGFloat {
        let em = settings.paragraphSpacing ?? max(0.55, paper.text.paragraphSpacingEm)
        return max(10, bodyFontSize * CGFloat(em))
    }

    var maxContentWidth: CGFloat {
        let norm = TypesetCard.normalizeBodyWidth(settings.bodyWidth)
        if norm >= 0.75 { return 740 }
        if norm <= 0.25 { return 540 }
        return 640
    }
}

// MARK: - Shared Typeset Popover (`Aa` — Mirrors `TypesetCard` Exactly)

/// Reusable `Aa` typography popover for Audiobook & Podcast reader views, editing the exact same
/// shared `ReaderSettings`, `Papers.shared`, and `FontShelf.shared` as the book reader.
struct ReaderMediaTypesetCard: View {
    @Bindable var appearance: ReaderMediaAppearance
    @AppStorage(EInk.key) private var einkOn = false
    @AppStorage private var audioFocus: Bool
    @State private var showMore = false
    #if os(macOS)
    @State private var fontRow = FontRow.ids()
    var onOpenFontBook: (() -> Void)? = nil
    #endif
    private let tint = YYTint.standard

    init(
        appearance: ReaderMediaAppearance,
        audioFocusKey: String = "media.audioFocus",
        defaultAudioFocus: Bool = true,
        onOpenFontBook: (() -> Void)? = nil
    ) {
        self.appearance = appearance
        _audioFocus = AppStorage(wrappedValue: defaultAudioFocus, audioFocusKey)
        #if os(macOS)
        self.onOpenFontBook = onOpenFontBook
        #endif
    }

    private static let highlightStyles: [(ReadHighlightStyle, String)] = [
        (.text, String(localized: "变色")),
        (.fill, String(localized: "底色")),
        (.sweep, String(localized: "流光")),
        (.focus, String(localized: "聚光")),
        (.line, String(localized: "墨线")),
    ]

    private static let sizes = 12.0 ... 34.0
    private static let spacings: [Double?] = [1.6, nil, 2.2]
    private static var spacingItems: [(Int, String)] {
        [
            (0, String(localized: "紧凑")),
            (1, String(localized: "适中")),
            (2, String(localized: "宽松")),
        ]
    }

    private var followAppearance: Binding<Bool> {
        Binding(
            get: { PaperAppearance.shared.follow },
            set: { PaperAppearance.shared.setFollow($0, in: appearance.settings) { appearance.update($0) } }
        )
    }

    var body: some View {
        Group {
            if showMore {
                moreLayoutSection
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    papersSection
                    fontsSection
                    fontSizeSlider
                    metricsGrid
                }
            }
        }
        #if os(macOS)
        .frame(width: 272)
        #endif
        .padding(.horizontal, 16)
        .padding(.top, YYUI.sheetCardTop)
        .padding(.bottom, 14)
        .animation(YYMotion.layout, value: showMore)
    }

    private var papersSection: some View {
        let choice = appearance.resolvedPaper.choiceID
        let mine = Papers.shared.list
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("纸色").font(.yy(size: 11, weight: .semibold)).foregroundStyle(YYColor.t2)
                Spacer()
                Text("跟随外观").font(.yy(size: 11)).foregroundStyle(YYColor.t2)
                YYSwitch(isOn: followAppearance, label: String(localized: "跟随外观"))
            }
            #if os(macOS)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 5), spacing: 6) {
                ForEach(YYPaper.all) { p in
                    PaperTile(paper: p, texture: p.hasNoiseTexture ? .grain : .none, name: p.name, selected: choice == p.id) {
                        if let id = Paper(id: p.id) {
                            PaperAppearance.shared.pick(preset: id, in: appearance.settings) { appearance.update($0) }
                        }
                    }
                }
                ForEach(TypesetCard.visibleMacCustomPapers(mine, activeID: choice), id: \.id) { custom in
                    PaperTile(
                        paper: YYPaper(custom: custom),
                        texture: custom.texture,
                        bgImage: custom.bgImage,
                        bgImageMode: custom.bgImageMode ?? .cover,
                        bgImageOpacity: custom.bgImageOpacity ?? 1.0,
                        name: custom.name,
                        selected: choice == custom.id
                    ) {
                        PaperAppearance.shared.pick(custom: custom, in: appearance.settings) { appearance.update($0) }
                    }
                }
            }
            #else
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(YYPaper.all) { p in
                        PaperTile(paper: p, texture: p.hasNoiseTexture ? .grain : .none, name: p.name, selected: choice == p.id) {
                            if let id = Paper(id: p.id) {
                                PaperAppearance.shared.pick(preset: id, in: appearance.settings) { appearance.update($0) }
                            }
                        }
                    }
                    ForEach(mine, id: \.id) { custom in
                        PaperTile(
                            paper: YYPaper(custom: custom),
                            texture: custom.texture,
                            bgImage: custom.bgImage,
                            bgImageMode: custom.bgImageMode ?? .cover,
                            bgImageOpacity: custom.bgImageOpacity ?? 1.0,
                            name: custom.name,
                            selected: choice == custom.id
                        ) {
                            PaperAppearance.shared.pick(custom: custom, in: appearance.settings) { appearance.update($0) }
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            #endif
        }
        .opacity(einkOn ? 0.45 : 1)
        .disabled(einkOn)
    }

    @ViewBuilder private var fontsSection: some View {
        #if os(iOS)
        PhoneFontTiles(selected: FontShelf.id(of: appearance.settings), titled: false, strip: true) { id in
            appearance.update { FontShelf.shared.apply(id, to: &$0) }
            FontShelf.shared.ensure(id)
        }
        #else
        let ids: [String] = {
            var list = FontShelf.builtIn + fontRow.filter { !FontShelf.builtIn.contains($0) }
            let now = FontShelf.id(of: appearance.settings)
            if !list.contains(now) { list.append(now) }
            return list
        }()
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
            ForEach(ids, id: \.self) { id in
                FontTile(
                    id: id,
                    selected: FontShelf.id(of: appearance.settings) == id,
                    pick: {
                        appearance.update { FontShelf.shared.apply(id, to: &$0) }
                        FontShelf.shared.ensure(id)
                    },
                    remove: FontShelf.builtIn.contains(id) ? nil : {
                        FontRow.remove(id)
                        fontRow = FontRow.ids()
                        if FontShelf.id(of: appearance.settings) == id {
                            appearance.update { FontShelf.shared.apply("system", to: &$0) }
                        }
                    },
                    compact: true
                )
            }
            if let onOpenFontBook {
                MoreFontsTile(open: onOpenFontBook, compact: true)
            }
        }
        .animation(YYMotion.layout, value: fontRow)
        .onAppear { fontRow = FontRow.ids() }
        .onReceive(NotificationCenter.default.publisher(for: .fontsChanged)) { _ in fontRow = FontRow.ids() }
        .onReceive(NotificationCenter.default.publisher(for: FontRow.changed)) { _ in fontRow = FontRow.ids() }
        #endif
    }

    private var fontSizeSlider: some View {
        HStack(spacing: 12) {
            Text("A").font(YYUI.serif(12)).foregroundStyle(YYColor.t1)
            Slider(
                value: Binding(
                    get: { appearance.settings.fontSize },
                    set: { val in appearance.update { $0.fontSize = val } }
                ),
                in: Self.sizes,
                step: 1
            )
            .controlSize(.small)
            .tint(ReaderMediaPalette.accent(for: appearance.paper))
            Text("A").font(YYUI.serif(18)).foregroundStyle(YYColor.t1)
            Text("\(Int(appearance.settings.fontSize))")
                .font(.yy(size: 12, weight: .bold))
                .monospacedDigit()
                .frame(minWidth: 26)
                .frame(height: 26)
                .background(YYColor.card, in: .rect(cornerRadius: 8))
                .shadow(color: .black.opacity(0.06), radius: 1, y: 1)
        }
        .padding(.leading, 6)
        .padding(.trailing, 4)
        .frame(height: 34)
        .background(YYColor.inset, in: .rect(cornerRadius: 12))
    }

    private var metricsGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                Text("字重").font(.yy(size: 11.5)).foregroundStyle(YYColor.t2)
                Segments(
                    items: TypesetCard.weightItems,
                    selection: Binding(
                        get: { TypesetCard.normalizeWeight(appearance.settings.fontWeight) },
                        set: { w in appearance.update { $0.fontWeight = w } }
                    ),
                    small: true
                ) { w, title in
                    Text(title)
                        .font(.yy(size: 11, weight: TypesetCard.swiftWeight(w)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            GridRow {
                Text("行距").font(.yy(size: 11.5)).foregroundStyle(YYColor.t2)
                Segments(
                    items: Self.spacingItems,
                    selection: Binding(
                        get: { Self.spacings.firstIndex(of: appearance.settings.lineHeight) ?? -1 },
                        set: { i in appearance.update { $0.lineHeight = Self.spacings[i] } }
                    ),
                    small: true
                ) { _, title in
                    Text(title).lineLimit(1)
                }
            }
            GridRow {
                Text("边距").font(.yy(size: 11.5)).foregroundStyle(YYColor.t2)
                Segments(
                    items: TypesetCard.marginItems,
                    selection: Binding(
                        get: { appearance.settings.insets?.left == nil ? TypesetCard.normalizeBodyWidth(appearance.settings.bodyWidth) : -1 },
                        set: { w in appearance.update { $0.bodyWidth = w; $0.insets?.left = nil; $0.insets?.right = nil } }
                    ),
                    small: true
                ) { _, title in
                    Text(title).lineLimit(1)
                }
            }
            GridRow {
                Text("高亮").font(.yy(size: 11.5)).foregroundStyle(YYColor.t2)
                Segments(
                    items: Self.highlightStyles,
                    selection: Binding(
                        get: { appearance.settings.readHighlight ?? .text },
                        set: { style in appearance.update { $0.readHighlight = style } }
                    ),
                    small: true
                ) { _, title in
                    Text(title).lineLimit(1).minimumScaleFactor(0.75)
                }
            }
            }

            Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.top, 2)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("伴听呼吸聚焦")
                        .font(.yy(size: 12, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                    Text("播放时轻柔退暗邻段，悬停即清晰")
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                }
                Spacer(minLength: 4)
                YYSwitch(isOn: $audioFocus, label: String(localized: "伴听呼吸聚焦"))
            }

            Button { showMore = true } label: {
                HStack(spacing: 8) {
                    Text("更多").font(.yy(size: 12.5)).foregroundStyle(YYColor.t1)
                    Spacer()
                    HStack(spacing: 3) {
                        Text("段距、对齐与标点")
                        Image(systemName: "chevron.right").font(.yy(size: 9, weight: .semibold))
                    }
                    .font(.yy(size: 11)).foregroundStyle(YYColor.t3)
                }
                .frame(height: 34)
                .overlay(alignment: .top) { Rectangle().fill(YYColor.line).frame(height: 0.5) }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private var moreLayoutSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { showMore = false } label: {
                Label("排版", systemImage: "chevron.left")
                    .font(.yy(size: 12.5, weight: .semibold))
                    .foregroundStyle(ReaderMediaPalette.accent(for: appearance.paper))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)

            HStack {
                Text("段距").font(.yy(size: 12.5)).foregroundStyle(YYColor.t1)
                Spacer()
                Segments(
                    items: [(Double?.some(0), String(localized: "无")), (nil, String(localized: "适中")), (.some(1.6), String(localized: "宽"))],
                    selection: Binding(
                        get: { appearance.settings.paragraphSpacing },
                        set: { val in appearance.update { $0.paragraphSpacing = val } }
                    ),
                    small: true
                ) { _, t in Text(t) }
                .frame(width: 170)
            }

            HStack {
                Text("两端对齐").font(.yy(size: 12.5)).foregroundStyle(YYColor.t1)
                Spacer()
                Segments(
                    items: [(Bool?.none, String(localized: "跟随原书")), (.some(true), String(localized: "两端对齐")), (.some(false), String(localized: "左对齐"))],
                    selection: Binding(
                        get: { appearance.settings.justify },
                        set: { val in appearance.update { $0.justify = val } }
                    ),
                    small: true
                ) { _, t in Text(t).lineLimit(1).minimumScaleFactor(0.75) }
                .frame(width: 170)
            }

            HStack {
                Text("中文标点挤压").font(.yy(size: 12.5)).foregroundStyle(YYColor.t1)
                Spacer()
                YYSwitch(
                    isOn: Binding(
                        get: { appearance.settings.compress },
                        set: { val in appearance.update { $0.compress = val } }
                    ),
                    label: String(localized: "中文标点挤压")
                )
            }
        }
    }
}

// MARK: - Shared Cover / Listen-Only Stage (Unified with Book `ListenOnlyCoverStage`)

/// Quiet minimalist listen-only cover shared by Audiobook and Podcast screens, matching the
/// ebook `ListenOnlyCover` prototype (thin-line headset + bold serif title + 「纯听模式 · 已隐藏正文」 +
/// 「显示原文」), with tap-to-reveal 3-line focus lyrics.
struct ReaderMediaListenOnlyCover: View {
    let paper: YYPaper
    let title: String
    let lines: (prev: String?, current: String?, next: String?)
    var emptyHint: String = String(localized: "轻按下方播放开始听书")
    var onSeekPrev: (() -> Void)? = nil
    var onSeekNext: (() -> Void)? = nil
    let onShowText: () -> Void

    var body: some View {
        ListenOnlyCoverStage(
            paper: paper,
            title: title,
            lines: lines,
            emptyHint: emptyHint,
            onSeekPrev: onSeekPrev,
            onSeekNext: onSeekNext,
            onShowText: onShowText
        )
    }
}

#if os(macOS)
// MARK: - macOS Brightness & Eye-Care Overlay (Exact Match to `MacReaderView`)

struct MacReaderBrightnessOverlay: View {
    let paper: YYPaper
    @AppStorage(MacReaderBrightness.followKey) private var brightnessFollow = true
    @AppStorage(MacReaderBrightness.valueKey) private var readerBrightness = 0.72
    @AppStorage(MacReaderBrightness.eyeCareKey) private var eyeCare = false

    var body: some View {
        ZStack {
            if eyeCare, !paper.isEink {
                Color(hex: "#F5A63B")
                    .opacity(paper.isDark ? 0.08 : 0.12)
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
            if !brightnessFollow, !paper.isEink {
                let dim = max(0.0, (1.0 - min(max(readerBrightness, 0.35), 1.0)) * 0.62)
                Color.black.opacity(dim)
                    .ignoresSafeArea()
            }
        }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.2), value: eyeCare)
    }
}

// MARK: - macOS Shared `···` More Popover (Exact Visual Sibling of `MacReaderMorePopover`)

struct ReaderMediaMoreRowPalette {
    let ink: Color
    let ink2: Color
    let ink3: Color
    let rowHover: Color
    let onTrack: Color
    let onKnob: Color
    let offTrack: Color
}

/// Reusable 280pt `···` popover for Audiobook and Podcast reader screens, keeping the exact
/// Day/Night polarity bar, screen brightness slider, eye-care toggle, cover/listen-only toggle,
/// bottom-capsule pin toggle, and reading settings shortcut from `MacReaderMorePopover`.
struct ReaderMediaMorePopover<ExtraRows: View>: View {
    @Bindable var appearance: ReaderMediaAppearance
    @Binding var listenOnly: Bool
    var onExportNotes: (() -> Void)? = nil
    let dismiss: () -> Void
    @ViewBuilder let extraRows: (_ palette: ReaderMediaMoreRowPalette) -> ExtraRows

    @Environment(\.colorScheme) private var scheme
    @Environment(\.openSettings) private var openSettings
    @AppStorage(MacReaderBrightness.followKey) private var followSystem = true
    @AppStorage(MacReaderBrightness.valueKey) private var readerBrightness = 0.72
    @AppStorage(MacReaderBrightness.eyeCareKey) private var eyeCare = false
    @AppStorage(MacReaderCapsulePrefs.pinnedKey) private var capsulePinned = false
    @AppStorage(EInk.key) private var einkOn = false

    private var dark: Bool { scheme == .dark }
    private var resolvedPaper: PaperAppearance.Resolved { appearance.resolvedPaper }
    private var cardBg: Color { einkOn ? YYColor.bg : (dark ? Color(hex: "#212327") : Color(hex: "#FFFFFF")) }
    private var insetBg: Color { einkOn ? YYColor.bg : (dark ? Color(hex: "#282B30") : Color(hex: "#F1F0EE")) }
    private var lineColor: Color { einkOn ? YYColor.t1 : (dark ? Color.white.opacity(0.085) : Color.black.opacity(0.075)) }
    private var ink: Color { einkOn ? YYColor.t1 : (dark ? Color(hex: "#ECEEEF") : Color(hex: "#2A2B2E")) }
    private var ink2: Color { einkOn ? YYColor.t2 : (dark ? Color(hex: "#A0A4AB") : Color(hex: "#6E6B68")) }
    private var ink3: Color { einkOn ? YYColor.t3 : (dark ? Color(hex: "#747880") : Color(hex: "#8A8682")) }
    private var rowHover: Color { einkOn ? YYColor.inset : (dark ? Color.white.opacity(0.07) : Color.black.opacity(0.045)) }
    private var switchOnTrack: Color { einkOn ? YYColor.t1 : (dark ? Color(hex: "#7FD0B5") : Color(hex: "#246858")) }
    private var switchOnKnob: Color { einkOn ? YYColor.bg : (dark ? Color(hex: "#151618") : Color(hex: "#FFFFFF")) }
    private var switchOffTrack: Color { einkOn ? YYColor.line : (dark ? Color(hex: "#3A3C44") : Color(hex: "#DFDDD8")) }

    private var palette: ReaderMediaMoreRowPalette {
        ReaderMediaMoreRowPalette(ink: ink, ink2: ink2, ink3: ink3, rowHover: rowHover, onTrack: switchOnTrack, onKnob: switchOnKnob, offTrack: switchOffTrack)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Section 1: Display (Day/Night + Brightness + Eye-Care)
            VStack(spacing: 10) {
                if !einkOn { paperStrip }
                brightnessSection
                if !einkOn {
                    MacPopoverToggleRow(
                        icon: "eye",
                        title: String(localized: "护眼柔光"),
                        shortcut: nil,
                        isOn: eyeCare,
                        ink: ink,
                        ink2: ink2,
                        ink3: ink3,
                        hoverBg: rowHover,
                        onTrack: switchOnTrack,
                        onKnob: switchOnKnob,
                        offTrack: switchOffTrack
                    ) {
                        eyeCare.toggle()
                    }
                    .padding(.top, -2)
                }
            }
            .padding(.bottom, 8)

            divider

            // Section 2: Cover Mode + Capsule Lock + Medium-Specific Controls
            VStack(spacing: 4) {
                MacPopoverToggleRow(
                    icon: "headphones",
                    title: String(localized: "纯听封面模式"),
                    shortcut: nil,
                    isOn: listenOnly,
                    ink: ink,
                    ink2: ink2,
                    ink3: ink3,
                    hoverBg: rowHover,
                    onTrack: switchOnTrack,
                    onKnob: switchOnKnob,
                    offTrack: switchOffTrack
                ) {
                    withAnimation(YYMotion.standard) { listenOnly.toggle() }
                }

                MacPopoverToggleRow(
                    icon: "captions.bubble",
                    title: String(localized: "桌面书词"),
                    shortcut: "⌥⇧D",
                    isOn: CaptionEngine.shared.shouldDisplayOverlay,
                    ink: ink,
                    ink2: ink2,
                    ink3: ink3,
                    hoverBg: rowHover,
                    onTrack: switchOnTrack,
                    onKnob: switchOnKnob,
                    offTrack: switchOffTrack
                ) {
                    CaptionEngine.shared.toggleEnabledFromUI()
                }

                MacPopoverToggleRow(
                    icon: "pin",
                    title: String(localized: "锁定底部胶囊"),
                    shortcut: nil,
                    isOn: capsulePinned,
                    ink: ink,
                    ink2: ink2,
                    ink3: ink3,
                    hoverBg: rowHover,
                    onTrack: switchOnTrack,
                    onKnob: switchOnKnob,
                    offTrack: switchOffTrack
                ) {
                    capsulePinned.toggle()
                }

                if let onExportNotes {
                    MacPopoverActionRow(
                        icon: "square.and.arrow.up",
                        iconColor: ink2,
                        title: String(localized: "导出笔记"),
                        ink: ink,
                        hoverBg: rowHover
                    ) {
                        Text("Markdown")
                            .font(.yy(size: 10.5))
                            .foregroundStyle(ink3)
                    } action: {
                        dismiss()
                        onExportNotes()
                    }
                }

                extraRows(palette)
            }
            .padding(.vertical, 6)

            divider

            MacPopoverActionRow(
                icon: "slider.horizontal.3",
                iconColor: ink2,
                title: String(localized: "更多阅读设置"),
                ink: ink,
                hoverBg: rowHover
            ) {
                Text("⌘,")
                    .font(.yy(size: 10.5))
                    .foregroundStyle(ink3)
            } action: {
                dismiss()
                UserDefaults.standard.set(SettingsPage.reading.rawValue, forKey: "settings.page")
                openSettings()
            }
            .padding(.top, 2)
        }
        .frame(width: 280)
        .padding(12)
    }

    private var divider: some View {
        Rectangle()
            .fill(lineColor)
            .frame(height: 0.5)
            .padding(.horizontal, -2)
            .padding(.vertical, 2)
    }

    private var paperStrip: some View {
        let isDark = resolvedPaper.isDark
        let items: [(String, String, Bool)] = [
            (String(localized: "日间"), "sun.max", false),
            (String(localized: "夜间"), "moon", true),
        ]
        return HStack(spacing: 4) {
            ForEach(items, id: \.2) { label, icon, wantDark in
                let on = isDark == wantDark
                Button {
                    if isDark != wantDark {
                        PaperAppearance.shared.togglePolarity(in: appearance.settings) { appearance.update($0) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: icon)
                            .font(.yy(size: 12, weight: .medium))
                            .foregroundStyle(on ? ink : ink2)
                        Text(label)
                            .font(.yy(size: 11.5, weight: .medium))
                            .foregroundStyle(on ? ink : ink2)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(on ? cardBg : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: on && !dark ? .black.opacity(0.06) : .clear, radius: 1.5, y: 0.5)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(insetBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var brightnessSection: some View {
        VStack(spacing: 6) {
            HStack {
                Text("屏幕亮度")
                    .font(.yy(size: 11.5, weight: .medium))
                    .foregroundStyle(ink2)
                Spacer()
                Button {
                    withAnimation(YYMotion.quick) { followSystem.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text("跟随系统")
                            .font(.yy(size: 11))
                            .foregroundStyle(ink3)
                        MacMoreMiniSwitch(isOn: followSystem, onTrack: switchOnTrack, onKnob: switchOnKnob, offTrack: switchOffTrack)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            if !followSystem {
                HStack(spacing: 8) {
                    Image(systemName: "sun.min").font(.yy(size: 11)).foregroundStyle(ink3)
                    Slider(value: $readerBrightness, in: 0.35 ... 1.0)
                        .controlSize(.small)
                        .tint(YYTint.standard.fill)
                    Image(systemName: "sun.max").font(.yy(size: 12)).foregroundStyle(ink2)
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(insetBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }
}

// MARK: - macOS Shared 392pt Bottom Reader Capsule (Matches `MacReaderView.capsule` Exactly)

/// Exact `392pt` bottom floating glass capsule matching `MacReaderView.swift`:
/// `[☰]` (anchored quick-TOC popover) · `[🎧 title / subtitle ⌄]` (listen popover) · `[‹]` · `[▶]` · `[›]` · `[📌]`
/// with a `2pt` progress hairline along its bottom rim.
struct ReaderMediaBottomCapsule<TocPopoverContent: View, PopoverContent: View>: View {
    let paper: YYPaper
    let tint: YYTint
    let isPlaying: Bool
    let title: String
    let subtitle: String
    let progress: Double
    let tocHelp: String
    let prevHelp: String
    let nextHelp: String
    @Binding var tocPopoverShown: Bool
    @Binding var popoverShown: Bool
    @Binding var capsulePinned: Bool
    let onPrev: () -> Void
    let onTogglePlay: () -> Void
    let onNext: () -> Void
    @ViewBuilder let tocPopoverContent: () -> TocPopoverContent
    @ViewBuilder let popoverContent: () -> PopoverContent

    @State private var hoverToc = false
    @State private var hoverListen = false
    @State private var hoverPin = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 25, style: .continuous)
        let pine = ReaderMediaPalette.accent(for: paper)
        let tocFill: Color = if tocPopoverShown {
            ReaderMediaPalette.accentWash(for: paper)
        } else if hoverToc {
            paper.ink.opacity(paper.isDark ? 0.12 : 0.07)
        } else {
            .clear
        }
        let fill: Color = if popoverShown {
            paper.line.opacity(0.85)
        } else if hoverListen {
            paper.ink.opacity(paper.isDark ? 0.13 : 0.085)
        } else {
            paper.isEink ? paper.bg : paper.ink.opacity(paper.isDark ? 0.07 : 0.045)
        }

        HStack(spacing: 4) {
            Button {
                popoverShown = false
                tocPopoverShown.toggle()
            } label: {
                Image(systemName: "list.bullet")
                    .font(.yy(size: 13, weight: .medium))
                    .foregroundStyle(tocPopoverShown ? pine : (hoverToc ? paper.ink : paper.ink2))
                    .frame(width: 28, height: 28)
                    .background(tocFill, in: .circle)
                    .frame(width: 32, height: 36)
                    .contentShape(.rect)
            }
            .onHover { hoverToc = $0 }
            .animation(YYMotion.quick, value: hoverToc)
            .animation(YYMotion.quick, value: tocPopoverShown)
            .help(tocHelp)
            .popover(isPresented: $tocPopoverShown, arrowEdge: .top) {
                tocPopoverContent()
                    .presentationBackground(YYColor.card)
            }

            Button {
                tocPopoverShown = false
                popoverShown.toggle()
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            if isPlaying {
                                SpeakingBars(color: pine, paused: false)
                                    .frame(width: 11, height: 10)
                            } else {
                                Image(systemName: "headphones")
                                    .font(.yy(size: 10, weight: .semibold))
                                    .foregroundStyle(paper.ink2)
                            }
                            Text(title)
                                .font(.yy(size: 12, weight: .semibold))
                                .foregroundStyle(paper.ink)
                        }
                        Text(subtitle)
                            .font(.yy(size: 10))
                            .foregroundStyle(paper.ink2)
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "chevron.up")
                        .font(.yy(size: 9.5, weight: .semibold))
                        .foregroundStyle(paper.ink2.opacity(0.85))
                        .rotationEffect(.degrees(popoverShown ? 180 : 0))
                        .animation(YYMotion.quick, value: popoverShown)
                }
                .padding(.horizontal, 9)
                .frame(height: 36)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            paper.isEink ? paper.line : paper.ink.opacity(paper.isDark ? 0.1 : 0.06),
                            lineWidth: 0.5
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .onHover { hoverListen = $0 }
            .animation(YYMotion.quick, value: hoverListen)
            .popover(isPresented: $popoverShown, arrowEdge: .top) {
                popoverContent()
                    .presentationBackground(YYColor.card)
            }

            Button(action: onPrev) {
                Image(systemName: "chevron.left")
                    .font(.yy(size: 13, weight: .semibold))
                    .frame(width: 30, height: 36)
            }
            .help(prevHelp)

            Button(action: onTogglePlay) {
                let pine = paper.isDark ? Color(hex: "#7FD0B5") : Color(hex: "#246858")
                let playBg: Color = paper.isEink
                    ? .clear
                    : (paper.isDark ? pine.opacity(0.18) : Color(hex: "#EAF4F0"))
                let playEdge: Color = paper.isEink
                    ? paper.ink
                    : pine.opacity(paper.isDark ? 0.36 : 0.30)
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .animation(YYMotion.quick, value: isPlaying)
                    .font(.yy(size: 13.5, weight: .semibold))
                    .foregroundStyle(paper.isEink ? paper.ink : pine)
                    .offset(x: isPlaying ? 0 : 1)
                    .frame(width: 36, height: 36)
                    .background(playBg, in: .circle)
                    .overlay(Circle().strokeBorder(playEdge, lineWidth: 0.65))
            }
            .help(isPlaying ? String(localized: "暂停 空格") : String(localized: "播放 空格"))

            Button(action: onNext) {
                Image(systemName: "chevron.right")
                    .font(.yy(size: 13, weight: .semibold))
                    .frame(width: 30, height: 36)
            }
            .help(nextHelp)

            Button { capsulePinned.toggle() } label: {
                let pine = paper.isEink ? paper.ink : (paper.isDark ? Color(hex: "#7FD0B5") : Color(hex: "#246858"))
                let pinFill: Color = if capsulePinned {
                    paper.isEink ? paper.ink.opacity(0.12) : pine.opacity(paper.isDark ? 0.18 : 0.12)
                } else if hoverPin {
                    paper.ink.opacity(paper.isDark ? 0.12 : 0.07)
                } else {
                    .clear
                }
                Image(systemName: capsulePinned ? "pin.fill" : "pin")
                    .font(.yy(size: 11.5, weight: .semibold))
                    .foregroundStyle(capsulePinned ? pine : (hoverPin ? paper.ink : paper.ink2))
                    .rotationEffect(.degrees(capsulePinned ? 0 : 35))
                    .frame(width: 28, height: 28)
                    .background(pinFill, in: .circle)
                    .frame(width: 30, height: 36)
                    .contentShape(.rect)
            }
            .onHover { hoverPin = $0 }
            .animation(YYMotion.quick, value: capsulePinned)
            .animation(YYMotion.quick, value: hoverPin)
            .help(capsulePinned ? String(localized: "取消锁定：移开鼠标自动隐藏") : String(localized: "锁定胶囊：常驻显示"))
        }
        .buttonStyle(.plain)
        .foregroundStyle(paper.ink)
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .frame(width: 392)
        .clipShape(shape)
        .yyGlass(shape, fill: paper.glass, shadow: paper.isDark ? 0.42 : 0.09, liquid: !paper.isEink)
        .overlay(alignment: .bottom) {
            let pine = paper.isEink ? paper.ink : (paper.isDark ? Color(hex: "#7FD0B5") : Color(hex: "#246858"))
            GeometryReader { g in
                Capsule().fill(paper.line)
                Capsule()
                    .fill(pine.opacity(paper.isEink ? 1 : 0.78))
                    .frame(width: g.size.width * min(1, max(0, progress)))
                    .animation(YYMotion.standard, value: progress)
            }
            .frame(height: 2)
            .padding(.horizontal, 22)
            .padding(.bottom, 1)
        }
        .overlay(shape.strokeBorder(paper.line, lineWidth: 0.5))
    }
}

/// Click-through AppKit tracking strip along the bottom edge of macOS media reader views.
/// Mirrors `MacReaderBottomHoverSensor`: detects pointer entry/exit without blocking clicks or scrolling.
struct ReaderMediaBottomHoverSensor: NSViewRepresentable {
    var onHoverChange: (Bool) -> Void

    func makeNSView(context: Context) -> SensorNSView {
        let view = SensorNSView()
        view.onHoverChange = onHoverChange
        return view
    }

    func updateNSView(_ nsView: SensorNSView, context: Context) {
        nsView.onHoverChange = onHoverChange
    }

    final class SensorNSView: NSView {
        var onHoverChange: ((Bool) -> Void)?
        private var tracking: NSTrackingArea?
        private var isInside = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            guard NSEvent.pressedMouseButtons == 0 else { return }
            setInside(true)
        }

        override func mouseMoved(with event: NSEvent) {
            guard NSEvent.pressedMouseButtons == 0 else { return }
            setInside(true)
        }

        override func mouseExited(with event: NSEvent) {
            setInside(false)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { setInside(false) }
            super.viewWillMove(toWindow: newWindow)
        }

        private func setInside(_ next: Bool) {
            guard isInside != next else { return }
            isInside = next
            onHoverChange?(next)
        }
    }
}
#endif
