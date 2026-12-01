import SwiftUI
import YuyueCore

// MARK: - ReadHighlightStyle metadata

extension ReadHighlightStyle {
    static let allOrdered: [ReadHighlightStyle] = [.text, .fill, .sweep, .focus, .line]

    var css: String {
        switch self {
        case .text: "text"
        case .fill: "fill"
        case .sweep: "sweep"
        case .focus: "focus"
        case .line: "line"
        }
    }

    var title: String {
        switch self {
        case .text: String(localized: "文字变色")
        case .fill: String(localized: "底色高亮")
        case .sweep: String(localized: "流光扫读")
        case .focus: String(localized: "聚光专注")
        case .line: String(localized: "墨线")
        }
    }

    var detail: String {
        switch self {
        case .text: String(localized: "朗读中的句子直接变色，干净无下划线")
        case .fill: String(localized: "柔和荧光底色贴合字高，醒目不刺眼")
        case .sweep: String(localized: "柔光底色随声音进度流畅推进")
        case .focus: String(localized: "柔化周围文字，视线自然聚焦当前句")
        case .line: String(localized: "经典细墨线随声音在句底生长")
        }
    }
}

// MARK: - Hex & ColorPair helpers (shared with ColorRules.swift)

enum YYHexColor {
    static let autoLightHex = "#1F5CC4"
    static let autoDarkHex = "#7BB6FA"

    static func rgb(from hex: String) -> (Double, Double, Double) {
        let s = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard s.count == 6, let v = UInt64(s, radix: 16) else { return (0.12, 0.36, 0.77) }
        return (Double((v >> 16) & 0xFF) / 255.0, Double((v >> 8) & 0xFF) / 255.0, Double(v & 0xFF) / 255.0)
    }

    static func hexString(from color: Color) -> String {
        #if canImport(AppKit)
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0.12, green: 0.36, blue: 0.77, alpha: 1)
        let r = Int((ns.redComponent * 255).rounded())
        let g = Int((ns.greenComponent * 255).rounded())
        let b = Int((ns.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", min(max(r, 0), 255), min(max(g, 0), 255), min(max(b, 0), 255))
        #else
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X",
                      min(max(Int((r * 255).rounded()), 0), 255),
                      min(max(Int((g * 255).rounded()), 0), 255),
                      min(max(Int((b * 255).rounded()), 0), 255))
        #endif
    }

    static func inkColorsCSS(for spec: String?) -> String? {
        guard let spec, !spec.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let p = resolveColorPair(spec: spec, darkOverride: nil)
        return "--yy-read-l:\(p.light);--yy-read-d:\(p.dark);--yy-read-bg-l:\(p.bgLight);--yy-read-bg-d:\(p.bgDark)"
    }

    static func previewColors(spec: String?, dark: Bool, style: ReadHighlightStyle, paper: YYPaper) -> (fg: Color, bg: Color) {
        if let spec, !spec.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let p = resolveColorPair(spec: spec, darkOverride: nil)
            let fg = Color(hex: dark ? p.dark : p.light)
            return (fg, fg.opacity(dark ? 0.30 : 0.22))
        }
        switch style {
        case .line:
            return (paper.accent, paper.accent.opacity(dark ? 0.28 : 0.20))
        case .fill, .sweep, .focus:
            if dark {
                let gold = Color(hex: "#E9D28C")
                return (gold, gold.opacity(0.24))
            } else {
                return (Color(hex: "#C8921A"), Color(hex: "#EFE3B8").opacity(0.86))
            }
        case .text:
            let fg = Color(hex: dark ? autoDarkHex : autoLightHex)
            return (fg, fg.opacity(dark ? 0.28 : 0.21))
        }
    }

    static func swatchLabel(for spec: String?, palette: [ColorSwatch]) -> String {
        guard let spec, !spec.isEmpty else { return String(localized: "跟随纸色") }
        if let found = palette.first(where: { $0.id.caseInsensitiveCompare(spec) == .orderedSame }) {
            return found.name
        }
        return spec.uppercased()
    }
}

extension Notification.Name {
    /// Posted when read-aloud highlight style or color changes so every open reader window
    /// updates immediately even with per-book typography.
    static let readHighlightChanged = Notification.Name("yuyue.readHighlightChanged")
}

// MARK: - Calm Live Miniature Book Page Preview

struct ReadHighlightPreviewCard: View {
    let style: ReadHighlightStyle
    let colorSpec: String?
    @Binding var previewDark: Bool

    private var paper: YYPaper { previewDark ? Paper.kamiNight.tokens : Paper.kami.tokens }

    var body: some View {
        let colors = YYHexColor.previewColors(spec: colorSpec, dark: previewDark, style: style, paper: paper)
        let dimOther: Double = style == .focus ? 0.34 : 1.0

        VStack(alignment: .leading, spacing: YYUI.s(7)) {
            HStack {
                Text("朗读效果预览")
                    .font(YYUI.font(10, .medium))
                    .foregroundStyle(paper.ink.opacity(0.5))
                Spacer()
                Button {
                    withAnimation(YYMotion.quick) { previewDark.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: previewDark ? "moon.fill" : "sun.max.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(previewDark ? "夜间纸" : "日间纸")
                            .font(YYUI.font(9.5, .medium))
                    }
                    .foregroundStyle(paper.ink.opacity(0.75))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(paper.ink.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: YYUI.s(5)) {
                Text("他往车外看了看，说：")
                    .font(.system(size: YYUI.s(13.5), design: .serif))
                    .foregroundStyle(paper.ink)
                    .opacity(dimOther)

                activeLine(colors: colors)

                Text("我看那边月台的栅栏外有几个卖东西的等着顾客。")
                    .font(.system(size: YYUI.s(13.5), design: .serif))
                    .foregroundStyle(paper.ink)
                    .opacity(dimOther)
            }
            .fixedSize(horizontal: false, vertical: true)
            .animation(YYMotion.quick, value: style)
            .animation(YYMotion.quick, value: colorSpec)
        }
        .padding(.horizontal, YYUI.s(14))
        .padding(.vertical, YYUI.s(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(previewDark ? Color.white.opacity(0.12) : YYColor.line, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private func activeLine(colors: (fg: Color, bg: Color)) -> some View {
        let fullText = String(localized: "“我买几个橘子去。你就在此地，不要走动。”")
        let splitCount = max(1, Int(Double(fullText.count) * 0.65))
        let splitIdx = fullText.index(fullText.startIndex, offsetBy: min(fullText.count, splitCount))
        let spoken = String(fullText[..<splitIdx])
        let unspoken = String(fullText[splitIdx...])
        let baseFont = Font.system(size: YYUI.s(13.5), weight: style == .focus ? .medium : .regular, design: .serif)

        switch style {
        case .text:
            (Text(verbatim: spoken).foregroundStyle(colors.fg) + Text(verbatim: unspoken).foregroundStyle(paper.ink))
                .font(baseFont)
                .fixedSize(horizontal: false, vertical: true)
        case .fill:
            Text(verbatim: fullText)
                .font(baseFont)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(paper.ink)
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(alignment: .leading) {
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(colors.bg)
                            .frame(width: geo.size.width * 0.66)
                    }
                }
        case .sweep:
            Text(verbatim: fullText)
                .font(baseFont)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(paper.ink)
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(alignment: .leading) {
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [colors.bg.opacity(0.55), colors.bg, colors.fg.opacity(0.36)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: geo.size.width * 0.66)
                    }
                }
        case .focus:
            (Text(verbatim: spoken).foregroundStyle(colorSpec != nil ? colors.fg : paper.ink)
                + Text(verbatim: unspoken).foregroundStyle(paper.ink))
                .font(baseFont)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(alignment: .leading) {
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(colors.bg.opacity(0.62))
                            .frame(width: geo.size.width * 0.66)
                    }
                }
        case .line:
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: fullText)
                    .font(baseFont)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(paper.ink)
                GeometryReader { geo in
                    Capsule()
                        .fill(colors.fg)
                        .frame(width: geo.size.width * 0.66, height: 2)
                }
                .frame(height: 2)
            }
        }
    }
}

// MARK: - 5-Style Single Row Picker (Matches Pass 1 clean layout)

struct ReadHighlightStyleRow: View {
    let selected: ReadHighlightStyle
    let accent: Color
    var compact = false
    let onSelect: (ReadHighlightStyle) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered: ReadHighlightStyle?

    var body: some View {
        HStack(spacing: compact ? 5 : 8) {
            ForEach(ReadHighlightStyle.allOrdered, id: \.self) { style in
                let on = selected == style
                let isHovered = hovered == style
                Button {
                    withAnimation(YYMotion.quick) { onSelect(style) }
                } label: {
                    VStack(spacing: compact ? 4 : 5) {
                        glyph(for: style)
                            .frame(maxWidth: .infinity)
                            .frame(height: compact ? 32 : 40)
                            .background(
                                scheme == .dark ? Color(hex: "#25262B") : Color(hex: "#FAF8F3"),
                                in: RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
                                    .strokeBorder(
                                        on ? accent : (isHovered ? YYColor.t3.opacity(0.55) : YYColor.line),
                                        lineWidth: on ? 1.75 : (isHovered ? 0.9 : 0.5)
                                    )
                            )
                        Text(style.title)
                            .font(YYUI.font(compact ? 10 : 10.5, on ? .semibold : .regular))
                            .foregroundStyle(on ? YYColor.t1 : (isHovered ? YYColor.t1 : YYColor.t2))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(YYPressStyle(scale: 0.96))
                .onHover { over in
                    withAnimation(YYMotion.quick) { hovered = over ? style : (hovered == style ? nil : hovered) }
                }
                .accessibilityLabel(Text(style.title))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private func glyph(for style: ReadHighlightStyle) -> some View {
        let ink = scheme == .dark ? Color(hex: "#E5E2DA") : Color(hex: "#26251F")
        switch style {
        case .text:
            HStack(spacing: 0) {
                Text(verbatim: "文字").foregroundStyle(accent).fontWeight(.semibold)
                Text(verbatim: "色").foregroundStyle(ink.opacity(0.45))
            }
            .font(.system(size: compact ? 10.5 : 12, design: .serif))
        case .fill:
            let fillWash = scheme == .dark ? Color(hex: "#E9D28C").opacity(0.28) : Color(hex: "#FBE7A0").opacity(0.90)
            Text("高亮")
                .font(.system(size: compact ? 10.5 : 11.5, design: .serif))
                .foregroundStyle(ink)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(alignment: .leading) {
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(fillWash)
                            .frame(width: g.size.width * 0.65)
                    }
                }
        case .sweep:
            let sweepStart = scheme == .dark ? Color(hex: "#E9D28C").opacity(0.12) : Color(hex: "#FBE7A0").opacity(0.45)
            let sweepEnd = scheme == .dark ? Color(hex: "#E9D28C").opacity(0.34) : Color(hex: "#F3D36B").opacity(0.92)
            Text("流光")
                .font(.system(size: compact ? 10.5 : 11.5, design: .serif))
                .foregroundStyle(ink)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(alignment: .leading) {
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [sweepStart, sweepEnd],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: g.size.width * 0.65)
                    }
                }
        case .focus:
            VStack(spacing: 2.5) {
                Capsule().fill(ink.opacity(0.18)).frame(width: 24, height: 1.8)
                Text("聚焦")
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold, design: .serif))
                    .foregroundStyle(ink)
                    .padding(.horizontal, 4)
                    .background(accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                Capsule().fill(ink.opacity(0.18)).frame(width: 20, height: 1.8)
            }
        case .line:
            VStack(spacing: 2.5) {
                Text("墨线")
                    .font(.system(size: compact ? 10.5 : 11.5, design: .serif))
                    .foregroundStyle(ink)
                Capsule().fill(accent).frame(width: 26, height: 2)
            }
        }
    }
}

// MARK: - Shared Curated Color Swatch Strip (5×2 literary named grid with subtle macOS hover)

struct ColorSwatchStrip: View {
    let selectedSpec: String?
    let allowAuto: Bool
    let dark: Bool
    let onSelect: (String?) -> Void

    @State private var customColor = Color(hex: YYHexColor.autoLightHex)
    @State private var hoveredCell: Cell?
    private let palette = colorPalette()

    private var isCustom: Bool {
        guard let s = selectedSpec, !s.isEmpty else { return false }
        return !palette.contains(where: { $0.id.caseInsensitiveCompare(s) == .orderedSame })
    }

    private enum Cell: Hashable {
        case auto
        case swatch(String)
        case custom
    }

    private var cells: [Cell] {
        var out: [Cell] = []
        if allowAuto { out.append(.auto) }
        out.append(contentsOf: palette.map { .swatch($0.id) })
        out.append(.custom)
        return out
    }

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 5)
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(cells, id: \.self) { cell in
                cellView(cell)
            }
        }
        .padding(.vertical, 2)
        .onAppear {
            if isCustom, let s = selectedSpec {
                customColor = Color(hex: s)
            }
        }
    }

    @ViewBuilder
    private func cellView(_ cell: Cell) -> some View {
        switch cell {
        case .auto:
            autoSwatch()
        case .swatch(let id):
            if let sw = palette.first(where: { $0.id == id }) {
                let on = selectedSpec?.caseInsensitiveCompare(sw.id) == .orderedSame
                let fill = Color(hex: dark ? sw.dark : sw.light)
                swatchDot(cell: cell, fill: fill, title: sw.name, selected: on) {
                    withAnimation(YYMotion.quick) { onSelect(sw.id) }
                }
            }
        case .custom:
            customPickerDot()
        }
    }

    private func autoSwatch() -> some View {
        let on = selectedSpec == nil || selectedSpec?.isEmpty == true
        let ringColor = Color(hex: dark ? YYHexColor.autoDarkHex : YYHexColor.autoLightHex)
        let hovered = hoveredCell == .auto
        return Button {
            withAnimation(YYMotion.quick) { onSelect(nil) }
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    Circle().fill(Color(hex: "#F5F4ED"))
                    Circle().fill(Color(hex: YYHexColor.autoLightHex))
                        .mask(HStack(spacing: 0) { Color.clear; Color.black })
                }
                .frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(YYColor.line, lineWidth: 0.75))
                .padding(2.5)
                .overlay(Circle().strokeBorder(on ? ringColor : (hovered ? YYColor.t3.opacity(0.45) : .clear), lineWidth: on ? 2 : 1))
                .scaleEffect(hovered && !on ? 1.08 : 1.0)
                Text("自动")
                    .font(YYUI.font(9.5, on ? .semibold : .regular))
                    .foregroundStyle(on ? YYColor.t1 : (hovered ? YYColor.t2 : YYColor.t3))
            }
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.94))
        .onHover { over in
            withAnimation(YYMotion.quick) { hoveredCell = over ? .auto : (hoveredCell == .auto ? nil : hoveredCell) }
        }
        .help(String(localized: "跟随纸色"))
        .accessibilityLabel(Text("跟随纸色"))
    }

    private func swatchDot(cell: Cell, fill: Color, title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        let hovered = hoveredCell == cell
        return Button(action: action) {
            VStack(spacing: 4) {
                Circle()
                    .fill(fill)
                    .frame(width: 22, height: 22)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                    .padding(2.5)
                    .overlay(Circle().strokeBorder(selected ? fill : (hovered ? fill.opacity(0.45) : .clear), lineWidth: selected ? 2 : 1))
                    .scaleEffect(hovered && !selected ? 1.08 : 1.0)
                Text(title)
                    .font(YYUI.font(9.5, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? YYColor.t1 : (hovered ? YYColor.t2 : YYColor.t3))
            }
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.94))
        .onHover { over in
            withAnimation(YYMotion.quick) { hoveredCell = over ? cell : (hoveredCell == cell ? nil : hoveredCell) }
        }
        .help(title)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func customPickerDot() -> some View {
        let hovered = hoveredCell == .custom
        return VStack(spacing: 4) {
            ZStack {
                Circle()
                    .fill(
                        AngularGradient(
                            colors: [
                                Color(hex: "#E86A5E"), Color(hex: "#E8B05C"), Color(hex: "#5DBB88"),
                                Color(hex: "#4B9CE2"), Color(hex: "#9B72CF"), Color(hex: "#E86A5E"),
                            ],
                            center: .center
                        )
                    )
                    .frame(width: 22, height: 22)
                    .overlay {
                        if isCustom, let spec = selectedSpec {
                            let p = resolveColorPair(spec: spec, darkOverride: nil)
                            Circle()
                                .fill(Color(hex: dark ? p.dark : p.light))
                                .frame(width: 12, height: 12)
                                .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
                        } else {
                            Image(systemName: "plus")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .padding(2.5)
                    .overlay(Circle().strokeBorder(isCustom ? YYTint.standard.accent : (hovered ? YYColor.t3.opacity(0.45) : .clear), lineWidth: isCustom ? 2 : 1))
                    .scaleEffect(hovered && !isCustom ? 1.08 : 1.0)
                    .allowsHitTesting(false)

                ColorPicker("", selection: Binding(
                    get: { customColor },
                    set: { next in
                        customColor = next
                        onSelect(YYHexColor.hexString(from: next))
                    }
                ), supportsOpacity: false)
                .labelsHidden()
                .opacity(0.02)
                .frame(width: 27, height: 27)
            }
            Text("自选")
                .font(YYUI.font(9.5, isCustom ? .semibold : .regular))
                .foregroundStyle(isCustom ? YYColor.t1 : (hovered ? YYColor.t2 : YYColor.t3))
        }
        .onHover { over in
            withAnimation(YYMotion.quick) { hoveredCell = over ? .custom : (hoveredCell == .custom ? nil : hoveredCell) }
        }
        .help(String(localized: "自定义颜色"))
        .accessibilityLabel(Text("自定义颜色"))
    }
}

// MARK: - Settings Card (macOS & iOS Settings → 朗读)

struct ReadHighlightSettingsCard: View {
    let library: Library
    @Environment(\.colorScheme) private var scheme
    @State private var settings = ReaderSettings.standard
    @State private var previewDark = false
    private let palette = colorPalette()

    private var activeStyle: ReadHighlightStyle { settings.readHighlight ?? .text }

    var body: some View {
        let previewPaper = previewDark ? Paper.kamiNight.tokens : Paper.kami.tokens
        let accent = YYHexColor.previewColors(spec: settings.readHighlightColor, dark: previewDark, style: activeStyle, paper: previewPaper).fg
        VStack(alignment: .leading, spacing: YYUI.s(12)) {
            ReadHighlightPreviewCard(style: activeStyle, colorSpec: settings.readHighlightColor, previewDark: $previewDark)

            VStack(alignment: .leading, spacing: YYUI.s(6)) {
                HStack {
                    Text("高亮方式")
                        .font(YYUI.font(11.5, .medium))
                        .foregroundStyle(YYColor.t1)
                    Spacer()
                    Text(activeStyle.detail)
                        .font(YYUI.font(10))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                ReadHighlightStyleRow(selected: activeStyle, accent: accent) { style in
                    update { $0.readHighlight = style }
                }
            }

            VStack(alignment: .leading, spacing: YYUI.s(6)) {
                HStack {
                    Text("高亮颜色")
                        .font(YYUI.font(11.5, .medium))
                        .foregroundStyle(YYColor.t1)
                    Spacer()
                    Text(YYHexColor.swatchLabel(for: settings.readHighlightColor, palette: palette))
                        .font(YYUI.font(10.5, .medium))
                        .foregroundStyle(YYColor.t2)
                }
                ColorSwatchStrip(
                    selectedSpec: settings.readHighlightColor,
                    allowAuto: true,
                    dark: previewDark
                ) { picked in
                    update { $0.readHighlightColor = picked }
                }
            }
        }
        .padding(.vertical, YYUI.s(12))
        #if os(macOS)
        .padding(.horizontal, 14)
        #endif
        .onAppear {
            settings = (try? library.core.readerSettings()) ?? .standard
            previewDark = scheme == .dark
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerSettingsChanged)) { _ in
            settings = (try? library.core.readerSettings()) ?? settings
        }
    }

    private func update(_ edit: (inout ReaderSettings) -> Void) {
        var next = settings
        edit(&next)
        guard next != settings else { return }
        settings = next
        try? library.core.setReaderSettings(settings: next)
        NotificationCenter.default.post(name: .readerSettingsChanged, object: nil)
        NotificationCenter.default.post(name: .readHighlightChanged, object: nil)
    }
}

// MARK: - Compact Settings Entry Row (macOS & iOS Settings → 朗读)

struct ReadHighlightSettingsRow: View {
    let library: Library
    var macCardStyle = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PhoneReadHighlightNavRow(library: library, macCardStyle: macCardStyle)
        }
        .buttonStyle(.plain)
    }
}

struct PhoneReadHighlightNavRow: View {
    let library: Library
    var macCardStyle = false

    @Environment(\.colorScheme) private var scheme
    @State private var settings = ReaderSettings.standard
    @State private var hovering = false
    private let palette = colorPalette()

    private var activeStyle: ReadHighlightStyle { settings.readHighlight ?? .text }

    var body: some View {
        let paper = scheme == .dark ? Paper.kamiNight.tokens : Paper.kami.tokens
        let accent = YYHexColor.previewColors(spec: settings.readHighlightColor, dark: scheme == .dark, style: activeStyle, paper: paper).fg
        let summary = "\(activeStyle.title) · \(YYHexColor.swatchLabel(for: settings.readHighlightColor, palette: palette))"

        HStack(spacing: YYUI.s(10)) {
            Image(systemName: "highlighter")
                .font(YYUI.font(macCardStyle ? 13 : 14, .medium))
                .foregroundStyle(accent)
                .frame(width: macCardStyle ? 26 : 22, height: macCardStyle ? 26 : 22)
                .background(accent.opacity(scheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text("朗读高亮")
                .font(YYUI.font(macCardStyle ? 12 : 12.5, .medium))
                .foregroundStyle(YYColor.t1)
            Spacer(minLength: YYUI.s(8))
            Circle()
                .fill(accent)
                .frame(width: 8, height: 8)
            Text(summary)
                .font(YYUI.font(macCardStyle ? 11 : 11.5))
                .foregroundStyle(YYColor.t2)
                .lineLimit(1)
            Image(systemName: "chevron.right")
                .font(YYUI.font(9.5, .semibold))
                .foregroundStyle(YYColor.t3)
        }
        .padding(.horizontal, macCardStyle ? 10 : 0)
        .frame(minHeight: macCardStyle ? 44 : YYUI.s(42))
        .background(macCardStyle && hovering ? YYColor.t1.opacity(0.035) : .clear, in: .rect(cornerRadius: 9))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onAppear {
            settings = (try? library.core.readerSettings()) ?? .standard
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerSettingsChanged)) { _ in
            settings = (try? library.core.readerSettings()) ?? settings
        }
        .onReceive(NotificationCenter.default.publisher(for: .readHighlightChanged)) { _ in
            settings = (try? library.core.readerSettings()) ?? settings
        }
    }
}

// MARK: - In-Popover Subpage inside MacReaderMorePopover (matches TypesetCard Aa → 更多)

#if os(macOS)
/// Slides in-place inside the `···` popover — zero dimming scrim and zero second-popover jump,
/// so the reader watches the live book page change instantaneously beside the popover.
struct ReadHighlightMoreSubpage: View {
    @Bindable var model: ReaderModel
    let onBack: () -> Void

    @State private var previewDark = false
    private let palette = colorPalette()
    private let tint = YYTint.standard

    private var activeStyle: ReadHighlightStyle { model.settings.readHighlight ?? .text }

    var body: some View {
        let resolved = PaperAppearance.shared.resolve(model.settings)
        let previewPaper = previewDark ? Paper.kamiNight.tokens : Paper.kami.tokens
        let accent = YYHexColor.previewColors(
            spec: model.settings.readHighlightColor,
            dark: previewDark,
            style: activeStyle,
            paper: previewPaper
        ).fg

        VStack(alignment: .leading, spacing: 11) {
            ZStack {
                Text("朗读高亮")
                    .font(.yy(size: 12.5, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                HStack {
                    Button(action: onBack) {
                        Label("更多", systemImage: "chevron.left")
                            .font(.yy(size: 12, weight: .semibold))
                            .foregroundStyle(tint.accent)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }

            ReadHighlightPreviewCard(
                style: activeStyle,
                colorSpec: model.settings.readHighlightColor,
                previewDark: $previewDark
            )

            VStack(alignment: .leading, spacing: 6) {
                Text("高亮方式")
                    .font(.yy(size: 11.5, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                ReadHighlightStyleRow(selected: activeStyle, accent: accent, compact: true) { style in
                    applyHighlight { $0.readHighlight = style }
                }
                Text(activeStyle.detail)
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Rectangle()
                .fill(YYColor.line)
                .frame(height: 0.5)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("高亮颜色")
                        .font(.yy(size: 11.5, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                    Spacer()
                    Text(YYHexColor.swatchLabel(for: model.settings.readHighlightColor, palette: palette))
                        .font(.yy(size: 10.5, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                }
                ColorSwatchStrip(
                    selectedSpec: model.settings.readHighlightColor,
                    allowAuto: true,
                    dark: previewDark
                ) { picked in
                    applyHighlight { $0.readHighlightColor = picked }
                }
            }
        }
        .onAppear { previewDark = resolved.isDark }
    }

    private func applyHighlight(_ edit: (inout ReaderSettings) -> Void) {
        model.update(edit)
        if var global = try? model.core.readerSettings(),
           global.readHighlight != model.settings.readHighlight || global.readHighlightColor != model.settings.readHighlightColor {
            global.readHighlight = model.settings.readHighlight
            global.readHighlightColor = model.settings.readHighlightColor
            try? model.core.setReaderSettings(settings: global)
        }
        NotificationCenter.default.post(name: .readerSettingsChanged, object: nil)
        NotificationCenter.default.post(name: .readHighlightChanged, object: nil)
    }
}
#endif

// MARK: - Standalone Pass-1 Sheet (retained for iOS / explicit sheet presentation)

struct ReadHighlightSheet: View {
    let library: Library
    var model: ReaderModel? = nil
    let done: () -> Void

    @State private var paper: CGFloat = 0

    private var sheetBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            YYGroup {
                ReadHighlightSettingsCard(library: library)
            }
            YYNote(String(localized: "支持文字变色、底色高亮、流光扫读、聚光专注与经典墨线，自动适配日夜纸色。"))
        }
        .padding(.horizontal, YYUI.s(20))
        .padding(.top, YYUI.s(8))
        .padding(.bottom, YYUI.s(10))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(spacing: 0) {
            YYSheetHeader(
                title: String(localized: "朗读高亮"),
                subtitle: String(localized: "作用于全部书 · 自动适配日夜纸色"),
                close: done
            )
            .padding(.leading, YYUI.s(20))
            .padding(.trailing, YYUI.s(16))
            .padding(.top, YYUI.sheetTop)
            .padding(.bottom, YYUI.s(4))
            .yySheetBlock()

            #if os(macOS)
            YYFitScroll(maxHeight: YYUI.s(520)) {
                sheetBody
            }
            #else
            ScrollView {
                sheetBody
            }
            .scrollBounceBehavior(.basedOnSize)
            #endif

            YYSheetFooter(
                primaryTitle: String(localized: "好了"),
                onPrimary: done
            )
            .yySheetBlock()
        }
        .background(YYColor.bg)
        #if os(macOS)
        .frame(width: YYUI.s(440))
        .fixedSize(horizontal: true, vertical: true)
        .paperWindow()
        .onPreferenceChange(YYSheetMeasure.self) { paper = $0 }
        .background(MacPaperSize(width: YYUI.s(440), height: paper))
        #else
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }
}

// MARK: - Compact 1-Line Row & In-Card Slide Subpage inside ListenCard (zero main-card bloat)

struct ReadHighlightListenRow: View {
    @Bindable var model: ReaderModel
    let onOpen: () -> Void
    @State private var hovering = false
    private let palette = colorPalette()

    private var activeStyle: ReadHighlightStyle { model.settings.readHighlight ?? .text }

    var body: some View {
        let resolved = PaperAppearance.shared.resolve(model.settings)
        let accent = YYHexColor.previewColors(
            spec: model.settings.readHighlightColor,
            dark: resolved.isDark,
            style: activeStyle,
            paper: resolved.tokens
        ).fg

        Button(action: onOpen) {
            HStack(spacing: 8) {
                Image(systemName: "highlighter")
                    .font(.yy(size: 12, weight: .medium))
                    .foregroundStyle(YYColor.t2)
                    .frame(width: 18)
                Text("朗读高亮")
                    .font(.yy(size: 12, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                Spacer()
                Circle()
                    .fill(accent)
                    .frame(width: 8.5, height: 8.5)
                Text("\(activeStyle.title) · \(YYHexColor.swatchLabel(for: model.settings.readHighlightColor, palette: palette))")
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.t2)
                Image(systemName: "chevron.right")
                    .font(.yy(size: 9.5, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .background(hovering ? YYColor.inset.opacity(0.65) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct ReadHighlightListenSubpage: View {
    @Bindable var model: ReaderModel
    let onBack: () -> Void
    @State private var previewDark = false
    private let palette = colorPalette()
    private let tint = YYTint.standard

    private var activeStyle: ReadHighlightStyle { model.settings.readHighlight ?? .text }

    var body: some View {
        let resolved = PaperAppearance.shared.resolve(model.settings)
        let previewPaper = previewDark ? Paper.kamiNight.tokens : Paper.kami.tokens
        let accent = YYHexColor.previewColors(
            spec: model.settings.readHighlightColor,
            dark: previewDark,
            style: activeStyle,
            paper: previewPaper
        ).fg

        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                Text("朗读高亮")
                    .font(.yy(size: 14, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                HStack {
                    Button(action: onBack) {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.yy(size: 12, weight: .semibold))
                            Text("听书")
                                .font(.yy(size: 13, weight: .medium))
                        }
                        .foregroundStyle(tint.accent)
                        .frame(minHeight: 32)
                        .contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.94))
                    Spacer()
                }
            }

            ReadHighlightPreviewCard(
                style: activeStyle,
                colorSpec: model.settings.readHighlightColor,
                previewDark: $previewDark
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("高亮方式")
                        .font(.yy(size: 11.5, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                    Spacer()
                    Text(activeStyle.detail)
                        .font(.yy(size: 10))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                ReadHighlightStyleRow(selected: activeStyle, accent: accent, compact: true) { style in
                    applyHighlight { $0.readHighlight = style }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("高亮颜色")
                        .font(.yy(size: 11.5, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                    Spacer()
                    Text(YYHexColor.swatchLabel(for: model.settings.readHighlightColor, palette: palette))
                        .font(.yy(size: 10.5, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                }
                ColorSwatchStrip(
                    selectedSpec: model.settings.readHighlightColor,
                    allowAuto: true,
                    dark: previewDark
                ) { picked in
                    applyHighlight { $0.readHighlightColor = picked }
                }
            }
        }
        .onAppear { previewDark = resolved.isDark }
    }

    private func applyHighlight(_ edit: (inout ReaderSettings) -> Void) {
        model.update(edit)
        if var global = try? model.core.readerSettings(),
           global.readHighlight != model.settings.readHighlight || global.readHighlightColor != model.settings.readHighlightColor {
            global.readHighlight = model.settings.readHighlight
            global.readHighlightColor = model.settings.readHighlightColor
            try? model.core.setReaderSettings(settings: global)
        }
        NotificationCenter.default.post(name: .readerSettingsChanged, object: nil)
        NotificationCenter.default.post(name: .readHighlightChanged, object: nil)
    }
}

// MARK: - Clean Collapsible Section inside ListenCard (retained for snapshot tests / previews)

struct ReadHighlightListenSection: View {
    @Bindable var model: ReaderModel
    @State private var expanded: Bool
    private let palette = colorPalette()

    init(model: ReaderModel, expanded: Bool = false) {
        self.model = model
        self._expanded = State(initialValue: expanded)
    }

    private var activeStyle: ReadHighlightStyle { model.settings.readHighlight ?? .text }

    var body: some View {
        let resolved = PaperAppearance.shared.resolve(model.settings)
        let accent = YYHexColor.previewColors(
            spec: model.settings.readHighlightColor,
            dark: resolved.isDark,
            style: activeStyle,
            paper: resolved.tokens
        ).fg

        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(YYMotion.layout) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "highlighter")
                        .font(.yy(size: 12, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: 18)
                    Text("朗读高亮")
                        .font(.yy(size: 12, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                    Spacer()
                    Circle()
                        .fill(accent)
                        .frame(width: 9, height: 9)
                    Text("\(activeStyle.title) · \(YYHexColor.swatchLabel(for: model.settings.readHighlightColor, palette: palette))")
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t2)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.yy(size: 9.5, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 2)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    ReadHighlightStyleRow(selected: activeStyle, accent: accent, compact: true) { style in
                        applyHighlight { $0.readHighlight = style }
                    }
                    ColorSwatchStrip(
                        selectedSpec: model.settings.readHighlightColor,
                        allowAuto: true,
                        dark: resolved.isDark
                    ) { picked in
                        applyHighlight { $0.readHighlightColor = picked }
                    }
                }
                .padding(.bottom, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func applyHighlight(_ edit: (inout ReaderSettings) -> Void) {
        model.update(edit)
        if var global = try? model.core.readerSettings(),
           global.readHighlight != model.settings.readHighlight || global.readHighlightColor != model.settings.readHighlightColor {
            global.readHighlight = model.settings.readHighlight
            global.readHighlightColor = model.settings.readHighlightColor
            try? model.core.setReaderSettings(settings: global)
        }
        NotificationCenter.default.post(name: .readerSettingsChanged, object: nil)
        NotificationCenter.default.post(name: .readHighlightChanged, object: nil)
    }
}
