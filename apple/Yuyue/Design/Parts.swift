import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The app's own pieces, for the screens drawn
/// with them instead of a system form. Sizes are design pixels, scaled up from a
/// phone mock to points.
enum YYUI {
    #if os(macOS)
    static let k: CGFloat = 1.13
    #else
    static let k: CGFloat = 1.2
    #endif

    /// A design size in points.
    static func s(_ px: CGFloat) -> CGFloat { px * k }

    /// Top inset for custom sheets (without a navigation bar).
    /// iOS clears both the rounded sheet top corners and, when a grabber pill is shown, the
    /// overlaid drag indicator (~10pt bottom); macOS keeps compact popover/sheet rhythm.
    #if os(iOS)
    static let sheetTop: CGFloat = s(18)           // 21.6pt — single-detent sheet without grabber
    static let sheetGrabberTop: CGFloat = s(22)    // 26.4pt — sheet with drag indicator / multi-detent
    static let sheetCardTop: CGFloat = 28          // card-led half sheet (ListenCard / TypesetCard)
    #else
    static let sheetTop: CGFloat = s(16)
    static let sheetGrabberTop: CGFloat = s(16)
    static let sheetCardTop: CGFloat = 16
    #endif

    static func font(_ px: CGFloat, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        design == .serif ? serif(s(px), weight) : .yy(size: s(px), weight: weight, design: design)
    }

    /// `--serif`: Songti. The system serif (New York) borrows its Chinese
    /// from a fallback that sets every ，and 。 nearly two characters wide.
    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let size = size * TextScale.shared.factor
        return hasSongti ? .custom("Songti SC", fixedSize: size).weight(weight) : .system(size: size, weight: weight, design: .serif)
    }

    #if os(macOS)
    private static let hasSongti = NSFont(name: "Songti SC", size: 12) != nil
    #else
    private static let hasSongti = UIFont(name: "Songti SC", size: 12) != nil
    #endif
}

extension YYColor {
    /// Warm terracotta for destructive swipe actions — explicit `.tint` prevents the root
    /// accent tint from overriding `role: .destructive` on iOS 26+, and keeps crisp white-icon
    /// contrast in dark mode.
    static let swipeDanger = Color.yyDynamic(light: YYRGBA(194, 71, 58), dark: YYRGBA(205, 84, 72))
}

/// 界面字体与文字大小: device-local UI font face (`appearance.font`) and discrete Telegram-style
/// UI text size stops (`appearance.textScale`: 偏小 / 标准 / 偏大 / 大号 / 特大). Views read it through
/// `Font.yy` and `YYUI.font`, so every screen redraws live when changed or undone.
@MainActor @Observable
final class UITypography {
    static let shared = UITypography()
    static let fontKey = "appearance.font"
    static let scaleKey = "appearance.textScale"
    static let followSystemKey = "appearance.followSystemTextScale"
    static let defaultFontID = "system"
    static let stops: [Double] = [0.92, 1.00, 1.08, 1.16, 1.24]
    static let defaultStopIndex = 1
    static let defaultScale: Double = 1.0

    private(set) var fontID: String = defaultFontID
    private(set) var userScale: Double = defaultScale
    private(set) var followSystem: Bool = true

    private init() {
        reloadFromDefaults()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { UITypography.shared.reloadFromDefaults() }
        }
    }

    static func stopIndex(for raw: Double) -> Int {
        guard raw.isFinite, raw > 0 else { return defaultStopIndex }
        var bestIdx = defaultStopIndex
        var bestDist = Double.greatestFiniteMagnitude
        for (i, stop) in stops.enumerated() {
            let dist = abs(stop - raw)
            if dist < bestDist {
                bestDist = dist
                bestIdx = i
            }
        }
        return bestIdx
    }

    static func clampScale(_ raw: Double) -> Double {
        stops[stopIndex(for: raw)]
    }

    static func scaleLabel(_ scale: Double) -> String {
        switch stopIndex(for: scale) {
        case 0: String(localized: "偏小")
        case 1: String(localized: "标准")
        case 2: String(localized: "偏大")
        case 3: String(localized: "大号")
        default: String(localized: "特大")
        }
    }

    func setFont(_ id: String) {
        let next = id.isEmpty ? Self.defaultFontID : id
        if fontID != next { fontID = next }
        UserDefaults.standard.set(next, forKey: Self.fontKey)
        if next != Self.defaultFontID {
            FontShelf.shared.ensure(next)
        }
    }

    func setFollowSystem(_ follow: Bool) {
        if followSystem != follow { followSystem = follow }
        UserDefaults.standard.set(follow, forKey: Self.followSystemKey)
    }

    func setScale(_ raw: Double) {
        let next = Self.clampScale(raw)
        #if os(iOS)
        if followSystem {
            followSystem = false
            UserDefaults.standard.set(false, forKey: Self.followSystemKey)
        }
        #endif
        if abs(userScale - next) > 0.0001 { userScale = next }
        UserDefaults.standard.set(next, forKey: Self.scaleKey)
    }

    func setStopIndex(_ index: Int) {
        let clampedIdx = min(Self.stops.count - 1, max(0, index))
        setScale(Self.stops[clampedIdx])
    }

    func reloadFromDefaults() {
        let d = UserDefaults.standard
        let nextFont = d.string(forKey: Self.fontKey).flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultFontID
        let nextScale = d.object(forKey: Self.scaleKey) != nil
            ? Self.clampScale(d.double(forKey: Self.scaleKey))
            : Self.defaultScale
        let nextFollow = d.object(forKey: Self.followSystemKey) != nil
            ? d.bool(forKey: Self.followSystemKey)
            : true
        if fontID != nextFont { fontID = nextFont }
        if abs(userScale - nextScale) > 0.0001 { userScale = nextScale }
        if followSystem != nextFollow { followSystem = nextFollow }
    }

    /// Resolved custom font family for UI text, or `nil` when using the system UI font.
    var activeFamily: String? {
        guard fontID != Self.defaultFontID else { return nil }
        return FontShelf.shared.family(fontID)
    }
}

/// 大字体: follows iOS Dynamic Type when `followSystem` is on, or the discrete in-app stop when
/// customized (`0.92–1.24`). Views read it through `Font.yy`, so they draw again when either changes.
@MainActor @Observable final class TextScale {
    static let shared = TextScale()
    private(set) var systemFactor: CGFloat = 1

    var factor: CGFloat {
        #if os(iOS)
        if UITypography.shared.followSystem {
            return systemFactor
        }
        return CGFloat(UITypography.shared.userScale)
        #else
        return CGFloat(UITypography.shared.userScale)
        #endif
    }

    private init() {
        #if os(iOS)
        update()
        NotificationCenter.default.addObserver(forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TextScale.shared.update() }
        }
        #endif
    }

    #if os(iOS)
    private func update() {
        systemFactor = min(1.5, max(0.85, UIFontMetrics(forTextStyle: .body).scaledValue(for: 17) / 17))
    }
    #endif
}

extension Font {
    /// UI font that follows 界面字体, 文字大小, and iOS Dynamic Type.
    static func yy(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        let scaled = size * TextScale.shared.factor
        if design == .default, let family = UITypography.shared.activeFamily {
            return .custom(family, fixedSize: scaled).weight(weight)
        }
        return .system(size: scaled, weight: weight, design: design)
    }
}

/// Telegram-style discrete ticked slider (`A ──┼──◉──┼──┼── A`) for 文字大小, with `标准` anchored
/// beneath the default stop so users can see and snap back to default effortlessly.
struct YYTextSizeSlider: View {
    let selectedIndex: Int
    var dimmed = false
    var accent: Color = YYTint.standard.fill
    let onSelect: (Int) -> Void
    @Environment(\.colorScheme) private var scheme

    private var count: Int { UITypography.stops.count }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(verbatim: "A")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(YYColor.t3)
                .frame(height: 20)
            GeometryReader { geo in
                let inset: CGFloat = 9
                let usable = max(1, geo.size.width - inset * 2)
                let stepW = usable / CGFloat(max(1, count - 1))
                let clampedIdx = min(count - 1, max(0, selectedIndex))
                let activeX = inset + stepW * CGFloat(clampedIdx)
                let defaultX = inset + stepW * CGFloat(UITypography.defaultStopIndex)

                ZStack(alignment: .topLeading) {
                    // Track background
                    Capsule()
                        .fill(YYColor.line)
                        .frame(width: usable, height: 3)
                        .offset(x: inset, y: 8.5)

                    // Active track fill
                    Capsule()
                        .fill(accent)
                        .frame(width: max(0, activeX - inset), height: 3)
                        .offset(x: inset, y: 8.5)

                    // Vertical tick marks
                    ForEach(0 ..< count, id: \.self) { i in
                        let x = inset + stepW * CGFloat(i)
                        Capsule()
                            .fill(i <= clampedIdx ? accent : YYColor.line)
                            .frame(width: 2.5, height: i == UITypography.defaultStopIndex ? 11 : 9)
                            .position(x: x, y: 10)
                    }

                    // Knob
                    Circle()
                        .fill(scheme == .dark ? Color(white: 0.92) : Color.white)
                        .frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(accent, lineWidth: 2))
                        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 2, y: 1)
                        .position(x: activeX, y: 10)

                    // "标准" marker anchored under the default stop
                    Text("标准")
                        .font(.system(size: 10, weight: clampedIdx == UITypography.defaultStopIndex ? .medium : .regular))
                        .foregroundStyle(clampedIdx == UITypography.defaultStopIndex ? YYColor.t2 : YYColor.t3)
                        .fixedSize()
                        .position(x: defaultX, y: 26)
                }
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let frac = min(1, max(0, (value.location.x - inset) / usable))
                            let next = Int((frac * CGFloat(count - 1)).rounded())
                            if next != clampedIdx {
                                onSelect(next)
                            } else if dimmed {
                                onSelect(clampedIdx)
                            }
                        }
                )
            }
            .frame(height: 33)
            .opacity(dimmed ? 0.62 : 1)
            .animation(YYMotion.quick, value: selectedIndex)
            .sensoryFeedback(.selection, trigger: selectedIndex)
            Text(verbatim: "A")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(YYColor.t2)
                .frame(height: 20)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("文字大小"))
        .accessibilityValue(Text(UITypography.scaleLabel(UITypography.stops[min(count - 1, max(0, selectedIndex))])))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                onSelect(min(count - 1, selectedIndex + 1))
            case .decrement:
                onSelect(max(0, selectedIndex - 1))
            @unknown default:
                break
            }
        }
    }
}

/// A page of these pieces on its grey ground.
struct YYPage<Content: View>: View {
    var background: Color = YYColor.bg
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, YYUI.s(16))
                .padding(.bottom, YYUI.s(20))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .top) { YYScrollOffsetAnchor() }
        }
        .yyScrollOffsetContainer()
        .scrollBounceBehavior(.basedOnSize)
        .background(background)
    }
}

/// A sheet's middle: as tall as what it holds, and only then a scroll, so the
/// footer sits under the rows instead of at the bottom of a tall empty frame.
struct YYFitScroll<Content: View>: View {
    var maxHeight: CGFloat
    /// The height the rows actually take, so a Mac sheet can size itself to them.
    var measured: Binding<CGFloat>? = nil
    @ViewBuilder var content: () -> Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        // A ScrollView's ideal height is only the rows. A fitted sheet then clips
        // the header and the footer that sit outside it. Short content is just the
        // rows; a long list is a scroll of `maxHeight`.
        let fits = contentHeight == 0 || contentHeight <= maxHeight
        Group {
            if fits {
                content()
                    .fixedSize(horizontal: false, vertical: true)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(key: YYFitHeight.self, value: proxy.size.height)
                        }
                    }
                    .yySheetBlock()
            } else {
                ScrollView { content() }
                    .frame(height: maxHeight)
                    .yySheetBlock()
            }
        }
        .onPreferenceChange(YYFitHeight.self) { new in
            guard new > 0, abs(new - contentHeight) > 0.5 else { return }
            contentHeight = new
            measured?.wrappedValue = new
        }
    }
}

private struct YYFitHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Heights of the header, the rows and the footer, added together.
struct YYSheetMeasure: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}

extension View {
    /// Reports this block's height so a Mac sheet can be exactly the paper.
    func yySheetBlock() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: YYSheetMeasure.self, value: proxy.size.height)
            }
        }
    }
}

/// A heading over a card, a grey note on its right.
struct YYLabel: View {
    let title: String
    var trailing: String?

    init(_ title: String, _ trailing: String? = nil) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(YYUI.font(12.5, .semibold)).foregroundStyle(YYColor.t1)
            Spacer()
            if let trailing { Text(trailing).font(YYUI.font(10.5)).foregroundStyle(YYColor.t3) }
        }
        .padding(.top, YYUI.s(18))
        .padding(.bottom, YYUI.s(8))
        .padding(.horizontal, YYUI.s(2))
    }
}

/// A grey line under a card.
struct YYNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(YYUI.font(10))
            .lineSpacing(YYUI.s(10) * 0.6)
            .foregroundStyle(YYColor.t3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, YYUI.s(6))
            .padding(.horizontal, YYUI.s(4))
    }
}

/// `.grp`: a white card of rows, a hairline between them.
struct YYGroup<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme
    @State private var fieldLabelWidth: CGFloat = 0

    var body: some View {
        YYDividedVStack(inset: 0) { content }
            .environment(\.yyFieldLabelWidth, fieldLabelWidth)
        .onPreferenceChange(YYFieldLabelWidthKey.self) { new in
            if abs(new - fieldLabelWidth) > 0.5 { fieldLabelWidth = new }
        }
        // Consume within this group so nested or outer groups measure only their own rows.
        .preference(key: YYFieldLabelWidthKey.self, value: 0)
        .padding(.horizontal, YYUI.s(12))
        .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(14)))
        .clipShape(.rect(cornerRadius: YYUI.s(14)))
        .overlay(RoundedRectangle(cornerRadius: YYUI.s(14)).strokeBorder(scheme == .dark ? Color.white.opacity(0.06) : YYColor.line, lineWidth: 0.5))
    }
}

private struct YYFieldLabelWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct YYFieldLabelWidthEnvKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private extension EnvironmentValues {
    var yyFieldLabelWidth: CGFloat {
        get { self[YYFieldLabelWidthEnvKey.self] }
        set { self[YYFieldLabelWidthEnvKey.self] = newValue }
    }
}

/// A white card on its own.
struct YYCardBackground: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @AppStorage(EInk.key) private var eink = false

    func body(content: Content) -> some View {
        content
            .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(16)))
            .overlay(RoundedRectangle(cornerRadius: YYUI.s(16)).strokeBorder(scheme == .dark ? Color.white.opacity(0.06) : YYColor.line, lineWidth: 0.5))
            .shadow(color: Color(yy: YYRGBA(51, 46, 41, scheme == .dark || eink ? 0 : 0.04)), radius: 1, y: 1)
    }
}

extension View {
    func yyCard() -> some View { modifier(YYCardBackground()) }
}

/// 动效: every animation in the app picks one of these.
/// Short, eased out, no bounce. With 减弱动态效果 or 墨水屏 on, things that move get there at once
/// and the rest only fades, quickly.
enum YYMotion {
    static var reduce: Bool {
        if EInk.on { return true }
        #if os(macOS)
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        return UIAccessibility.isReduceMotionEnabled
        #endif
    }

    /// Hover, press, an icon changing, a tick.
    static var quick: Animation { EInk.on ? .linear(duration: 0) : .easeOut(duration: reduce ? 0.1 : YYDuration.quick) }
    /// A card or panel coming and going, a colour, a progress line, a number.
    static var standard: Animation { EInk.on ? .linear(duration: 0) : (reduce ? .easeOut(duration: 0.15) : .spring(duration: YYDuration.standard, bounce: 0)) }
    /// Things moving to a new place: re-sorting, the sidebar's selection, opening and closing.
    /// Nil with 减弱动态效果 or 墨水屏: they're simply there.
    static var layout: Animation? { reduce ? nil : .spring(duration: YYDuration.layout, bounce: 0) }
    /// Going away, a little quicker than coming.
    static var exit: Animation {
        EInk.on ? .linear(duration: 0) : (reduce ? .easeOut(duration: 0.08) : .timingCurve(0.23, 1, 0.32, 1, duration: YYDuration.exit))
    }

    /// Content that changes in place (another 侧栏 page): fades in a few points lower.
    static var swap: AnyTransition {
        reduce ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 6)), removal: .opacity)
    }
}

/// A card grows out of what it points at as it appears — 0.94 → 1 from `anchor` with a fade —
/// so it reads as coming from the words chosen, not from nowhere. Its going is the container's
/// transition (a quick fade).
private struct YYPopOnAppear: ViewModifier {
    let anchor: UnitPoint
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(shown || YYMotion.reduce ? 1 : 0.94, anchor: anchor)
            .opacity(shown ? 1 : 0)
            .onAppear { withAnimation(YYMotion.standard) { shown = true } }
    }
}

extension View {
    func yyPopOnAppear(from anchor: UnitPoint) -> some View { modifier(YYPopOnAppear(anchor: anchor)) }
}

/// How a note (删除 · 撤销 and the rest) comes and goes.
struct YYToastMotion<Value: Equatable>: ViewModifier {
    let value: Value

    func body(content: Content) -> some View {
        content.animation(YYMotion.reduce ? .easeOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0), value: value)
    }
}

extension View {
    func yyToastMotion<Value: Equatable>(value: Value) -> some View { modifier(YYToastMotion(value: value)) }

    /// Lifted a little under the pointer (Mac). For things that open something: a book, a
    /// collection, a note. A press is the button's: `YYPressStyle`.
    func yyLift() -> some View { modifier(YYLift()) }
}

private struct YYLift: ViewModifier {
    @State private var hover = false
    @AppStorage(EInk.key) private var eink = false

    func body(content: Content) -> some View {
        let lift = hover && !YYMotion.reduce && !eink
        content
            .offset(y: lift ? -1.5 : 0)
            .shadow(color: .black.opacity(lift ? 0.10 : 0), radius: lift ? 10 : 0, y: lift ? 6 : 0)
            .animation(YYMotion.quick, value: lift)
            #if os(macOS)
            .onHover { hover = $0 }
            #endif
    }
}

/// A plain button that gives a little when pressed: down to 0.98, back as it's let go.
struct YYPressStyle: ButtonStyle {
    var scale: CGFloat = 0.98
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .scaleEffect(configuration.isPressed && !YYMotion.reduce ? scale : 1)
            .animation(.easeOut(duration: configuration.isPressed ? 0.08 : YYDuration.quick), value: configuration.isPressed)
    }
}

/// `.grp .row`: an icon, what it is, and a grey value with a chevron.
struct YYRow<Trailing: View>: View {
    let title: String
    var icon: String?
    var value: String?
    var chevron = false
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: YYUI.s(10)) {
            if let icon {
                Image(systemName: icon).font(YYUI.font(13)).foregroundStyle(YYColor.t2).frame(width: YYUI.s(15))
            }
            if let value, !value.isEmpty {
                let middle = value.contains("://") || value.contains("/") || value.contains("\\")
                YYRowTextLayout(gap: YYUI.s(8)) {
                    Text(title).font(YYUI.font(11.5)).foregroundStyle(YYColor.t1).lineLimit(1)
                    Text(value).font(YYUI.font(10.5).monospacedDigit()).foregroundStyle(YYColor.t3).lineLimit(1)
                        .truncationMode(middle ? .middle : .tail)
                }
            } else {
                Text(title).font(YYUI.font(11.5)).foregroundStyle(YYColor.t1).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            trailing
            if chevron {
                Image(systemName: "chevron.right").font(YYUI.font(9, .semibold)).foregroundStyle(YYColor.t3)
            }
        }
        .frame(minHeight: YYUI.s(38))
        .contentShape(.rect)
    }
}

private struct YYRowTextLayout: Layout {
    var gap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return subviews.first?.sizeThatFits(proposal) ?? .zero }
        let tIdeal = subviews[0].sizeThatFits(.unspecified)
        let vIdeal = subviews[1].sizeThatFits(.unspecified)
        let h = max(tIdeal.height, vIdeal.height)
        guard let w = proposal.width else {
            return CGSize(width: tIdeal.width + gap + vIdeal.width, height: h)
        }
        if !w.isFinite { return CGSize(width: 10_000, height: h) }
        return CGSize(width: max(0, w), height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else {
            subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: proposal)
            return
        }
        let maxW = bounds.width
        let tIdeal = subviews[0].sizeThatFits(.unspecified)
        let vIdeal = subviews[1].sizeThatFits(.unspecified)
        let tW: CGFloat
        let vW: CGFloat
        if tIdeal.width + gap + vIdeal.width <= maxW {
            tW = tIdeal.width
            vW = vIdeal.width
        } else {
            tW = min(tIdeal.width, max(maxW * 0.68, maxW - vIdeal.width - gap))
            vW = max(0, maxW - tW - gap)
        }
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: .init(width: max(0, tW), height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                          proposal: .init(width: max(0, vW), height: bounds.height))
    }
}

extension YYRow where Trailing == EmptyView {
    init(_ title: String, icon: String? = nil, value: String? = nil, chevron: Bool = false) {
        self.init(title: title, icon: icon, value: value, chevron: chevron) { EmptyView() }
    }
}

/// A field with its name in a shared column on the left; grows cleanly for longer English labels.
struct YYField<Field: View>: View {
    let label: String
    var labelWidth: CGFloat = 58
    @ViewBuilder let field: Field
    @Environment(\.yyFieldLabelWidth) private var groupLabelWidth

    var body: some View {
        HStack(spacing: YYUI.s(8)) {
            Text(label)
                .font(YYUI.font(11))
                .foregroundStyle(YYColor.t2)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: YYFieldLabelWidthKey.self, value: proxy.size.width)
                    }
                }
                .frame(minWidth: max(YYUI.s(labelWidth), groupLabelWidth), alignment: .leading)
            field.font(YYUI.font(11.5)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: YYUI.s(38))
    }
}

/// Set on a view drawn straight on 芦苇. Secondary pills there are the translucent warm white;
/// a card on that page turns it back off.
struct YYButtonOnPaperKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var yyButtonOnPaper: Bool {
        get { self[YYButtonOnPaperKey.self] }
        set { self[YYButtonOnPaperKey.self] = newValue }
    }
}

/// Three-stage choreography for in-place Save buttons (`方案 A · 温润纸笺`):
/// `idle` (保存 ⌘↩) → `saving` (spinner + 保存中, 460ms) → `saved` (jade wash + drawn ✓ 已保存, 1650ms) → `idle`.
enum YYSavePhase: Int, Equatable, Sendable {
    case idle = 0
    case saving = 1
    case saved = 2
}

@MainActor
@Observable
final class YYSaveFeedback {
    var phase: YYSavePhase = .idle
    private var task: Task<Void, Never>?

    func trigger() {
        task?.cancel()
        if EInk.on || YYMotion.reduce {
            phase = .saved
            task = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1400))
                guard !Task.isCancelled else { return }
                self?.phase = .idle
            }
            return
        }
        phase = .saving
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(460))
            guard !Task.isCancelled, let self else { return }
            self.phase = .saved
            try? await Task.sleep(for: .milliseconds(1650))
            guard !Task.isCancelled else { return }
            self.phase = .idle
        }
    }

    func reset() {
        task?.cancel()
        task = nil
        if phase != .idle { phase = .idle }
    }
}

/// The warm pill: a hairline, inner top porcelain highlight, and tucked dual shadows (`方案 A · 温润纸笺`).
struct YYPillLift {
    var fill: Color
    var ring: Color
    var near: Color
    var far: Color
    var lineWidth: CGFloat = 0.5
    var highlight: Color = .clear

    static func secondary(scheme: ColorScheme, onPaper: Bool, hover: Bool) -> YYPillLift {
        let paper = onPaper && scheme == .light
        let fill: Color = {
            if scheme == .dark { return hover ? Color(yy: YYRGBA(58, 59, 62)) : YYColor.pill }
            if hover { return Color(yy: YYRGBA(238, 234, 227)) }
            if paper { return Color(yy: YYRGBA(255, 255, 253, 0.72)) }
            return YYColor.pill
        }()
        let ring: Color = paper ? Color(yy: YYRGBA(80, 75, 55, 0.14)) : (hover && scheme == .light ? Color(yy: YYRGBA(80, 65, 45, 0.24)) : YYColor.pillLine)
        let near: Color
        let far: Color
        if scheme == .dark {
            near = .black.opacity(0.18)
            far = .black.opacity(0.14)
        } else if paper {
            near = Color(yy: YYRGBA(80, 75, 55, 0.06))
            far = Color(yy: YYRGBA(80, 75, 55, 0.12))
        } else {
            near = Color(yy: YYRGBA(80, 65, 45, 0.07))
            far = Color(yy: YYRGBA(80, 65, 45, 0.10))
        }
        return YYPillLift(fill: fill, ring: ring, near: near, far: far)
    }

    static func primary(tint: YYTint, scheme: ColorScheme, hover: Bool) -> YYPillLift {
        let spec = primaryPalette(tint: tint, scheme: scheme)
        let fill = hover ? spec.hoverFill : spec.fill
        let ring = hover ? spec.hoverEdge : spec.edge
        let near: Color = scheme == .dark ? .black.opacity(0.28) : Color(yy: YYRGBA(80, 65, 45, 0.06))
        let far: Color = scheme == .dark ? .clear : spec.shadow.opacity(hover ? 0.22 : 0.16)
        let highlight: Color = EInk.on ? .clear : Color.white.opacity(scheme == .dark ? 0.06 : 0.55)
        return YYPillLift(fill: fill, ring: ring, near: near, far: far, lineWidth: 0.75, highlight: highlight)
    }

    static func primaryInk(tint: YYTint, scheme: ColorScheme) -> Color {
        primaryPalette(tint: tint, scheme: scheme).ink
    }

    /// Quiet jade wash for an in-place action that just finished saving (`✓ 已保存`).
    static func saved(scheme: ColorScheme) -> YYPillLift {
        YYPillLift(
            fill: YYColor.ok.opacity(scheme == .dark ? 0.14 : 0.12),
            ring: YYColor.ok.opacity(scheme == .dark ? 0.32 : 0.28),
            near: .clear,
            far: .clear,
            lineWidth: 0.75,
            highlight: .clear
        )
    }

    static func ghost(hover: Bool) -> YYPillLift {
        YYPillLift(
            fill: hover ? YYColor.inset : .clear,
            ring: .clear,
            near: .clear,
            far: .clear,
            lineWidth: 0,
            highlight: .clear
        )
    }

    /// The chosen tag: the soft wash, no shadow of its own. The track carries the shadow.
    static func selected(tint: YYTint) -> YYPillLift {
        YYPillLift(fill: tint.soft, ring: .clear, near: .clear, far: .clear)
    }

    private struct PrimaryPalette {
        var fill: Color
        var hoverFill: Color
        var ink: Color
        var edge: Color
        var hoverEdge: Color
        var shadow: Color
    }

    private static func primaryPalette(tint: YYTint, scheme: ColorScheme) -> PrimaryPalette {
        if scheme == .dark {
            switch tint.id {
            case "sage":
                return PrimaryPalette(
                    fill: Color(yy: YYRGBA(37, 45, 37)),
                    hoverFill: Color(yy: YYRGBA(48, 60, 48)),
                    ink: Color(yy: YYRGBA(130, 180, 146)),
                    edge: Color(yy: YYRGBA(58, 74, 58)),
                    hoverEdge: Color(yy: YYRGBA(76, 98, 76)),
                    shadow: .black
                )
            case "mist":
                return PrimaryPalette(
                    fill: Color(yy: YYRGBA(37, 45, 53)),
                    hoverFill: Color(yy: YYRGBA(48, 59, 70)),
                    ink: Color(yy: YYRGBA(140, 174, 194)),
                    edge: Color(yy: YYRGBA(58, 74, 90)),
                    hoverEdge: Color(yy: YYRGBA(76, 98, 118)),
                    shadow: .black
                )
            case "blush":
                return PrimaryPalette(
                    fill: Color(yy: YYRGBA(51, 42, 42)),
                    hoverFill: Color(yy: YYRGBA(66, 53, 53)),
                    ink: Color(yy: YYRGBA(204, 138, 148)),
                    edge: Color(yy: YYRGBA(90, 74, 74)),
                    hoverEdge: Color(yy: YYRGBA(114, 92, 92)),
                    shadow: .black
                )
            default:
                return PrimaryPalette(
                    fill: Color(yy: YYRGBA(45, 39, 34)),
                    hoverFill: Color(yy: YYRGBA(60, 51, 44)),
                    ink: Color(yy: YYRGBA(200, 155, 112)),
                    edge: Color(yy: YYRGBA(90, 74, 58)),
                    hoverEdge: Color(yy: YYRGBA(114, 93, 73)),
                    shadow: .black
                )
            }
        } else {
            switch tint.id {
            case "sage":
                return PrimaryPalette(
                    fill: Color(yy: YYRGBA(222, 235, 225)),
                    hoverFill: Color(yy: YYRGBA(206, 224, 210)),
                    ink: Color(yy: YYRGBA(79, 118, 87)),
                    edge: Color(yy: YYRGBA(158, 189, 166)),
                    hoverEdge: Color(yy: YYRGBA(136, 173, 146)),
                    shadow: Color(yy: YYRGBA(79, 118, 87))
                )
            case "mist":
                return PrimaryPalette(
                    fill: Color(yy: YYRGBA(221, 231, 240)),
                    hoverFill: Color(yy: YYRGBA(205, 219, 232)),
                    ink: Color(yy: YYRGBA(79, 109, 136)),
                    edge: Color(yy: YYRGBA(159, 178, 197)),
                    hoverEdge: Color(yy: YYRGBA(137, 161, 184)),
                    shadow: Color(yy: YYRGBA(79, 109, 136))
                )
            case "blush":
                return PrimaryPalette(
                    fill: Color(yy: YYRGBA(242, 223, 225)),
                    hoverFill: Color(yy: YYRGBA(230, 205, 208)),
                    ink: Color(yy: YYRGBA(165, 101, 111)),
                    edge: Color(yy: YYRGBA(210, 161, 167)),
                    hoverEdge: Color(yy: YYRGBA(194, 140, 147)),
                    shadow: Color(yy: YYRGBA(165, 101, 111))
                )
            default:
                return PrimaryPalette(
                    fill: Color(yy: YYRGBA(242, 231, 219)),
                    hoverFill: Color(yy: YYRGBA(229, 213, 196)),
                    ink: Color(yy: YYRGBA(138, 101, 63)),
                    edge: Color(yy: YYRGBA(212, 179, 150)),
                    hoverEdge: Color(yy: YYRGBA(195, 158, 125)),
                    shadow: Color(yy: YYRGBA(138, 101, 63))
                )
            }
        }
    }
}

/// Exact CSS `box-shadow: inset 0 1px 0` crescent inside the border.
private nonisolated struct YYTopInnerRim<S: InsettableShape>: Shape {
    var shape: S
    var inset: CGFloat
    var thickness: CGFloat = 1

    func path(in rect: CGRect) -> Path {
        let inner = rect.insetBy(dx: inset, dy: inset)
        guard inner.width > 0, inner.height > 0 else { return Path() }
        var p = Path()
        p.addPath(shape.path(in: inner))
        p.addPath(shape.path(in: inner.offsetBy(dx: 0, dy: thickness)))
        return p
    }
}

struct YYShapeLift<S: InsettableShape>: View {
    var shape: S
    var lift: YYPillLift

    var body: some View {
        ZStack {
            if lift.far != .clear {
                // `0 4px 10px -3px`: inset 3pt before blurring so the shadow tucks cleanly under the bottom edge.
                shape.fill(lift.far)
                    .padding(3)
                    .offset(y: 4)
                    .blur(radius: 5)
            }
            if lift.near != .clear {
                // Light `0 1px 2px` / Dark `0 2px 6px`.
                shape.fill(lift.near)
                    .offset(y: 1)
                    .blur(radius: 1.5)
            }
            shape.fill(lift.fill)
                .overlay {
                    if lift.highlight != .clear {
                        YYTopInnerRim(shape: shape, inset: lift.lineWidth, thickness: 1)
                            .fill(lift.highlight, style: FillStyle(eoFill: true))
                            .clipShape(shape.inset(by: lift.lineWidth))
                    }
                }
                .overlay {
                    if lift.lineWidth > 0, lift.ring != .clear {
                        shape.strokeBorder(lift.ring, lineWidth: lift.lineWidth)
                    }
                }
        }
    }
}

struct YYCapsuleLift: View {
    var lift: YYPillLift
    var body: some View { YYShapeLift(shape: Capsule(), lift: lift) }
}

/// Chrome for a pill whose label already has its own padding. Hover, the light shadow, press 0.97.
struct YYPillChrome: ButtonStyle {
    enum Role { case secondary, primary, selected }
    var role = Role.secondary

    func makeBody(configuration: Configuration) -> some View {
        YYPillChromeBody(configuration: configuration, role: role)
    }
}

private struct YYPillChromeBody: View {
    let configuration: ButtonStyleConfiguration
    var role: YYPillChrome.Role
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.yyButtonOnPaper) private var onPaper
    @State private var hover = false

    var body: some View {
        configuration.label
            .background { YYCapsuleLift(lift: lift) }
            #if os(macOS)
            .background { YYHoverCursorBridge(isInteractive: enabled, hover: $hover) }
            #endif
            .contentShape(.capsule)
            .scaleEffect(enabled && configuration.isPressed && !YYMotion.reduce && !EInk.on ? 0.97 : 1)
            .animation(EInk.on || YYMotion.reduce ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: 0.14), value: configuration.isPressed)
            .opacity(enabled ? 1 : 0.42)
            #if os(macOS)
            .animation(EInk.on || YYMotion.reduce ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: 0.18), value: hover)
            .onHover { hover = $0 && enabled }
            #endif
    }

    private var lift: YYPillLift {
        let tint = YYTint.standard
        switch role {
        case .primary: return .primary(tint: tint, scheme: scheme, hover: hover)
        case .selected: return .selected(tint: tint)
        case .secondary: return .secondary(scheme: scheme, onPaper: onPaper, hover: hover)
        }
    }
}

/// Choices on a warm capsule track. The chosen one is the theme colour on a 10% wash; `small` is
/// the one at the end of a row. Heights stay as they are.
struct YYSegments<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var selection: T
    var counts: [T: Int] = [:]
    var small = false
    /// The chosen pill slides to its new place instead of jumping there.
    @Namespace private var chosen

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { value, title in
                let on = selection == value
                Button {
                    withAnimation(YYMotion.layout) { selection = value }
                } label: {
                    HStack(spacing: YYUI.s(4)) {
                        // A longer English label scales down smoothly instead of overflowing the track.
                        Text(title).lineLimit(1).minimumScaleFactor(small ? 0.5 : 0.75)
                        if let n = counts[value] {
                            Text("\(n)").font(YYUI.font(10).monospacedDigit()).foregroundStyle(YYColor.t3)
                        }
                    }
                    .font(YYUI.font(small ? 10 : 11, on ? .semibold : .regular))
                    .foregroundStyle(on ? YYColor.t1 : YYColor.t2)
                    .lineLimit(1)
                    .padding(.horizontal, small ? YYUI.s(8) : YYUI.s(5))
                    .frame(maxWidth: .infinity)
                    .frame(height: YYUI.s(small ? 22 : 28))
                    .background {
                        if on {
                            RoundedRectangle(cornerRadius: YYUI.s(small ? 7 : 9)).fill(YYColor.card)
                                .shadow(color: .black.opacity(0.07), radius: 1.5, y: 1)
                                .matchedGeometryEffect(id: "chosen", in: chosen)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(YYColor.inset, in: .rect(cornerRadius: YYUI.s(small ? 10 : 12)))
        .animation(YYMotion.layout, value: selection)
    }
}

/// A small grey label.
struct YYTag: View {
    let text: String
    var icon: String?

    var body: some View {
        HStack(spacing: YYUI.s(3)) {
            if let icon { Image(systemName: icon) }
            Text(text)
        }
        .font(YYUI.font(10, .medium))
        .foregroundStyle(YYColor.t2)
        .padding(.horizontal, YYUI.s(6))
        .padding(.vertical, YYUI.s(3))
        .background(YYColor.inset, in: .rect(cornerRadius: YYUI.s(5)))
    }
}

/// `.sw2`: a switch in the theme colour.
struct YYSwitch: View {
    @Binding var isOn: Bool
    var label = ""

    var body: some View {
        Toggle(label, isOn: $isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            #if os(macOS)
            .controlSize(.small)
            #endif
            .tint(YYTint.standard.fill)
    }
}

/// A pill button (`方案 A · 温润纸笺 · 语阅原味精修`).
/// - `main`: warm paper wash (`--tint-wash`), `0.75pt` hairline (`--tint-edge`), `1pt` top inner porcelain highlight,
///   tucked dual shadows, crisp hover shift + pointing-hand cursor, `0.97` press physics, and optional 3-stage
///   `idle → saving (spinner + 保存中) → saved (jade wash + drawn ✓ 已保存)` choreography.
/// - `ghost`: borderless quiet companion (`取消` / `关闭`) that reveals a warm `inset` capsule on hover.
/// - `card`, `raised`, `plain`: warm white pill; `danger`: warm pill in red; `soft`: tinted chip.
struct YYButtonStyle: ButtonStyle {
    enum Kind { case main, saved, ghost, card, raised, soft, plain, danger }
    enum Size { case small, regular, large }
    var kind = Kind.plain
    var size = Size.regular
    var wide = false
    /// A height from the dialog sheet, when it isn't one of the three sizes.
    var height: CGFloat? = nil
    /// Overrides the kind's ink. 加上了 is the warm pill in grey.
    var ink: Color? = nil
    /// A quiet shortcut beside the words, as 改好了 ↩ and 保存 ⌘↩.
    var hint: String? = nil
    /// Full 3-stage Save state (`idle → saving → saved`).
    var savePhase: YYSavePhase? = nil
    var savedTitle: String = String(localized: "已保存")

    func makeBody(configuration: Configuration) -> some View {
        YYPillButton(
            configuration: configuration,
            kind: kind,
            size: size,
            wide: wide,
            height: height,
            ink: ink,
            hint: hint,
            savePhase: savePhase,
            savedTitle: savedTitle
        )
    }
}

private struct YYPillButton: View {
    let configuration: ButtonStyleConfiguration
    var kind: YYButtonStyle.Kind
    var size: YYButtonStyle.Size
    var wide: Bool
    var height: CGFloat?
    var ink: Color?
    var hint: String?
    var savePhase: YYSavePhase?
    var savedTitle: String
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.yyButtonOnPaper) private var onPaper
    @State private var hover = false

    private static let pressCurve = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.14)
    private static let surfaceCurve = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.18)
    private static let stageCurve = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.19)

    private var resolvedStage: YYSavePhase? { savePhase }

    private var isSavedSurface: Bool {
        kind == .saved || resolvedStage == .saved
    }

    private var isBusyOrSaved: Bool {
        kind == .saved || (resolvedStage != nil && resolvedStage != .idle)
    }

    var body: some View {
        let box: CGFloat = height ?? { switch size { case .small: 26; case .regular: 30; case .large: 36 } }()
        let font: CGFloat = switch size { case .small: 11; case .regular: 12; case .large: 13 }
        let pad: CGFloat = switch size {
        case .small: 11
        case .regular: kind == .ghost ? 12 : 14
        case .large: 20
        }
        let tint = YYTint.standard
        let instant = EInk.on || YYMotion.reduce
        let canInteract = enabled && !isBusyOrSaved
        #if os(iOS)
        let hitDy = max(0, (44 - YYUI.s(box)) / 2)
        #else
        let hitDy: CGFloat = 0
        #endif

        Group {
            if let stage = resolvedStage {
                ZStack {
                    idleContent(font: font, tint: tint)
                        .modifier(YYStageLayerModifier(index: 0, activeIndex: stage.rawValue, instant: instant))

                    HStack(spacing: 6) {
                        YYButtonSpinner(active: stage == .saving && !instant)
                        Text("保存中")
                            .font(YYUI.font(font, .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(YYPillLift.primaryInk(tint: tint, scheme: scheme))
                    .modifier(YYStageLayerModifier(index: 1, activeIndex: stage.rawValue, instant: instant))

                    HStack(spacing: 6) {
                        YYButtonCheckmark(drawn: stage == .saved, instant: instant)
                        Text(savedTitle)
                            .font(YYUI.font(font, .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(YYColor.ok)
                    .modifier(YYStageLayerModifier(index: 2, activeIndex: stage.rawValue, instant: instant))
                }
                .animation(instant ? nil : Self.stageCurve, value: stage)
            } else {
                idleContent(font: font, tint: tint)
            }
        }
        .padding(.horizontal, YYUI.s(pad))
        .frame(maxWidth: wide ? .infinity : nil)
        .frame(height: YYUI.s(box))
        .background { YYCapsuleLift(lift: lift(tint)) }
        #if os(macOS)
        .background { YYHoverCursorBridge(isInteractive: canInteract, hover: $hover) }
        #endif
        #if os(iOS)
        .contentShape([.hoverEffect, .contextMenuPreview], .capsule)
        #else
        .contentShape(.focusEffect, .capsule)
        #endif
        .contentShape(.interaction, ExpandedCapsuleHit(dx: min(hitDy, 3), dy: hitDy))
        .scaleEffect(canInteract && configuration.isPressed && !instant ? 0.97 : 1)
        .animation(instant ? nil : Self.pressCurve, value: configuration.isPressed)
        .animation(instant ? nil : Self.surfaceCurve, value: isSavedSurface)
        .opacity(enabled || isBusyOrSaved ? 1 : 0.42)
        #if os(macOS)
        .animation(instant ? nil : Self.surfaceCurve, value: hover)
        .onHover { hover = $0 && canInteract }
        #endif
    }

    private func idleContent(font: CGFloat, tint: YYTint) -> some View {
        let weight: Font.Weight = switch kind {
        case .main, .saved: .semibold
        case .ghost, .danger: .medium
        default: .regular
        }
        return HStack(spacing: 6) {
            configuration.label
                .font(YYUI.font(font, weight))
                .lineLimit(1)
                .foregroundStyle(foreground(tint))
            if let hint {
                Text(hint)
                    .font(YYUI.font(10.5))
                    .foregroundStyle(kind == .main ? YYPillLift.primaryInk(tint: tint, scheme: scheme).opacity(0.6) : YYColor.t3)
            }
        }
    }

    private func foreground(_ tint: YYTint) -> Color {
        if isSavedSurface { return YYColor.ok }
        if let ink { return ink }
        switch kind {
        case .main: return YYPillLift.primaryInk(tint: tint, scheme: scheme)
        case .saved: return YYColor.ok
        case .ghost: return hover ? YYColor.t1 : YYColor.t2
        case .card, .soft: return tint.accent
        case .danger: return YYColor.danger
        case .raised, .plain: return YYColor.t1
        }
    }

    private func lift(_ tint: YYTint) -> YYPillLift {
        if isSavedSurface {
            return .saved(scheme: scheme)
        }
        let activeHover = hover && enabled && !isBusyOrSaved
        switch kind {
        case .main:
            return .primary(tint: tint, scheme: scheme, hover: activeHover)
        case .saved:
            return .saved(scheme: scheme)
        case .ghost:
            return .ghost(hover: activeHover)
        case .soft:
            let base = YYPillLift.secondary(scheme: scheme, onPaper: onPaper, hover: false)
            return YYPillLift(fill: activeHover ? YYPillLift.primary(tint: tint, scheme: scheme, hover: true).fill : tint.accentSoft, ring: tint.edge, near: base.near, far: base.far)
        case .danger:
            var lift = YYPillLift.secondary(scheme: scheme, onPaper: onPaper, hover: false)
            if activeHover {
                lift.fill = scheme == .dark ? Color(yy: YYRGBA(74, 46, 44)) : Color(yy: YYRGBA(250, 233, 229))
                lift.ring = YYColor.danger.opacity(0.28)
            }
            return lift
        case .card, .raised, .plain:
            return .secondary(scheme: scheme, onPaper: onPaper, hover: activeHover)
        }
    }
}

private struct YYStageLayerModifier: ViewModifier {
    let index: Int
    let activeIndex: Int
    let instant: Bool

    func body(content: Content) -> some View {
        let visible = index == activeIndex
        let dy: CGFloat = visible ? 0 : (index < activeIndex ? -5 : 5)
        content
            .opacity(visible ? 1 : 0)
            .offset(y: instant ? 0 : dy)
            .scaleEffect(instant ? 1 : (visible ? 1 : 0.96))
            .blur(radius: instant ? 0 : (visible ? 0 : 2))
            .allowsHitTesting(visible)
    }
}

private struct YYButtonSpinner: View {
    let active: Bool

    var body: some View {
        TimelineView(.animation(paused: !active)) { context in
            let progress = active
                ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.68) / 0.68
                : 0
            ZStack {
                Circle()
                    .stroke(lineWidth: 1.5)
                    .opacity(0.25)
                Circle()
                    .trim(from: 0, to: 0.25)
                    .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(progress * 360 - 90))
            }
            .frame(width: 14, height: 14)
        }
    }
}

private nonisolated struct YYCheckmarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 16
        let sy = rect.height / 16
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + 3 * sx, y: rect.minY + 8.5 * sy))
        p.addLine(to: CGPoint(x: rect.minX + 6.5 * sx, y: rect.minY + 12 * sy))
        p.addLine(to: CGPoint(x: rect.minX + 13 * sx, y: rect.minY + 4.5 * sy))
        return p
    }
}

private struct YYButtonCheckmark: View {
    let drawn: Bool
    let instant: Bool

    var body: some View {
        YYCheckmarkShape()
            .trim(from: 0, to: drawn ? 1 : 0)
            .stroke(style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
            .frame(width: 14, height: 14)
            .animation(
                instant ? nil : (drawn ? .timingCurve(0.23, 1, 0.32, 1, duration: 0.26) : .linear(duration: 0.01)),
                value: drawn
            )
    }
}

#if os(macOS)
/// AppKit tracking bridge that guarantees hover detection inside macOS sheets/popovers
/// and switches the pointer to `NSCursor.pointingHand` (`cursor: pointer` in the HTML prototype)
/// without intercepting clicks (`hitTest` returns `nil`).
private struct YYHoverCursorBridge: NSViewRepresentable {
    var isInteractive: Bool
    @Binding var hover: Bool

    func makeNSView(context: Context) -> TrackingNSView {
        let view = TrackingNSView()
        view.isInteractive = isInteractive
        view.onHoverChange = { inside in
            if hover != inside { hover = inside }
        }
        return view
    }

    func updateNSView(_ nsView: TrackingNSView, context: Context) {
        nsView.isInteractive = isInteractive
        nsView.onHoverChange = { inside in
            if hover != inside { hover = inside }
        }
        if !isInteractive && nsView.isInside {
            nsView.clearHoverState()
            DispatchQueue.main.async {
                if hover { hover = false }
            }
        }
    }

    final class TrackingNSView: NSView {
        var isInteractive = true
        var onHoverChange: ((Bool) -> Void)?
        private(set) var isInside = false
        private var tracking: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            isInside = true
            if isInteractive {
                NSCursor.pointingHand.set()
                onHoverChange?(true)
            }
        }

        override func mouseMoved(with event: NSEvent) {
            if isInteractive {
                NSCursor.pointingHand.set()
                if !isInside {
                    isInside = true
                    onHoverChange?(true)
                }
            }
        }

        override func mouseExited(with event: NSEvent) {
            if isInside {
                isInside = false
                onHoverChange?(false)
            }
            NSCursor.arrow.set()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                clearHoverState()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        func clearHoverState() {
            if isInside {
                isInside = false
                NSCursor.arrow.set()
            }
        }
    }
}
#endif

private nonisolated struct ExpandedCapsuleHit: Shape {
    var dx: CGFloat
    var dy: CGFloat
    func path(in rect: CGRect) -> Path {
        Capsule().path(in: rect.insetBy(dx: -dx, dy: -dy))
    }
}

/// A sheet's own title with × on the right. Optional ‹ on the left, as 替换规则's next page.
struct YYSheetHeader: View {
    let title: String
    var subtitle: String?
    var back: (() -> Void)? = nil
    /// nil: a page pushed inside a sheet, left with ‹ only.
    let close: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: YYUI.s(8)) {
            if let back {
                Button(action: back) {
                    Image(systemName: "chevron.left")
                        .font(YYUI.font(13, .semibold))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: YYUI.s(28), height: YYUI.s(28))
                        .contentShape(Rectangle().inset(by: -6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回")
            }
            YYHeaderTextLayout(gap: YYUI.s(8)) {
                Text(title).font(YYUI.font(15, .semibold)).foregroundStyle(YYColor.t1).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(YYUI.font(12)).foregroundStyle(YYColor.t3).lineLimit(1)
                }
            }
            if let close {
                Button(action: close) {
                    Image(systemName: "xmark").font(YYUI.font(10, .bold)).foregroundStyle(YYColor.t2)
                        .frame(width: YYUI.s(28), height: YYUI.s(28))
                        .background(YYColor.inset, in: .circle)
                        .contentShape(Circle().inset(by: -6))
                }
                .buttonStyle(YYPressStyle(scale: 0.94))
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("关闭")
            } else if let back {
                Button("", action: back).keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// A page in a sheet. On the Mac it heads itself — its title, ‹ when pushed, × to close —
    /// instead of the window's grey title strip and a 完成 bar along the bottom. On a phone it
    /// keeps the navigation bar's title.
    @ViewBuilder
    func yySheetPage(_ title: String, back: (() -> Void)? = nil, close: (() -> Void)? = nil) -> some View {
        #if os(macOS)
        self
            .safeAreaInset(edge: .top, spacing: 0) {
                YYSheetHeader(title: title, back: back, close: close)
                    .padding(.leading, YYUI.s(back == nil ? 20 : 12))
                    .padding(.trailing, YYUI.s(16))
                    .padding(.top, YYUI.s(14))
                    .padding(.bottom, YYUI.s(6))
                    .background(YYColor.bg)
            }
            .toolbar(.hidden)
            .navigationBarBackButtonHidden(true)
        #else
        self.navigationTitle(title)
        #endif
    }
}

private struct YYHeaderTextLayout: Layout {
    var gap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let ideals = subviews.map { $0.sizeThatFits(.unspecified) }
        let height = ideals.map(\.height).max() ?? 0
        let totalIdeal = ideals.map(\.width).reduce(0, +) + gap * CGFloat(max(0, ideals.count - 1))
        guard let w = proposal.width else { return CGSize(width: totalIdeal, height: height) }
        if !w.isFinite { return CGSize(width: 10_000, height: height) }
        return CGSize(width: max(0, w), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        if subviews.count == 1 {
            let tIdeal = subviews[0].sizeThatFits(.unspecified)
            let tW = min(tIdeal.width, bounds.width)
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                              proposal: .init(width: max(0, tW), height: bounds.height))
            return
        }
        let maxW = bounds.width
        let tIdeal = subviews[0].sizeThatFits(.unspecified)
        let sIdeal = subviews[1].sizeThatFits(.unspecified)
        let tW: CGFloat
        let sW: CGFloat
        if tIdeal.width + gap + sIdeal.width <= maxW {
            tW = tIdeal.width
            sW = sIdeal.width
        } else {
            let avail = max(0, maxW - gap)
            let cap = avail * 0.38
            if sIdeal.width <= cap {
                sW = sIdeal.width
                tW = max(0, avail - sW)
            } else if tIdeal.width <= cap {
                tW = tIdeal.width
                sW = max(0, avail - tW)
            } else {
                tW = avail * 0.65
                sW = max(0, avail - tW)
            }
        }
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: .init(width: max(0, tW), height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.minX + tW + gap, y: bounds.midY), anchor: .leading,
                          proposal: .init(width: max(0, sW), height: bounds.height))
    }
}

/// The sheet's bottom row: grey words on the left, 取消 then the action on the right.
struct YYSheetFooter: View {
    var extraTitle: String? = nil
    var extra: (() -> Void)? = nil
    var meta: String? = nil
    var secondaryTitle: String? = nil
    var onSecondary: (() -> Void)? = nil
    var secondaryDisabled = false
    var primaryTitle: String
    var primaryHint: String? = nil
    var onPrimary: () -> Void
    var primaryDisabled = false
    /// Phone sheets: the buttons share the row, the action on the right.
    var spread = false

    var body: some View {
        HStack(spacing: YYUI.s(8)) {
            if let extraTitle, let extra {
                Button(extraTitle, action: extra)
                    .buttonStyle(YYButtonStyle(kind: .plain, size: .small, wide: spread))
            }
            if let meta, !spread {
                Text(meta)
                    .font(YYUI.font(11.5))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
            }
            if !spread { Spacer(minLength: YYUI.s(8)) }
            if let secondaryTitle, let onSecondary {
                Button(secondaryTitle, action: onSecondary)
                    .buttonStyle(YYButtonStyle(kind: .plain, wide: spread, height: spread ? 40 : nil))
                    .disabled(secondaryDisabled)
            }
            Button(primaryTitle, action: onPrimary)
                .buttonStyle(YYButtonStyle(kind: .main, wide: spread, height: spread ? 40 : nil, hint: primaryHint))
                .disabled(primaryDisabled)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, YYUI.s(20))
        .padding(.top, YYUI.s(14))
        .padding(.bottom, YYUI.s(16))
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The tab bar's own icons (as Android draws them), for the places
/// that stand for the same thing: the Mac sidebar's 全部 is the 书架 tab.
enum PhoneTabIcon {
    /// An asset in the catalogue, drawn as a template (filled when selected, outline when unselected).
    static let shelf = "tab-shelf"
    static let shelfLine = "tab-shelf-line"
}

/// 黄 = 提醒，红 = 出错，绿 = 一般。The paper card uses one of these.
enum YYAlertTone {
    case warn, error, note

    var ink: Color {
        switch self {
        case .warn: Color(yy: YYRGBA(183, 121, 31))
        case .error: YYColor.danger
        case .note: YYTint.standard.onBlack
        }
    }

    var wash: Color {
        let tint = YYTint.standard
        switch self {
        case .warn: return Color(yy: YYRGBA(183, 121, 31, 0.12))
        case .error: return YYColor.danger.opacity(0.1)
        case .note: return tint.black
        }
    }
}

/// The four marks drawn on the dialog sheet: a tray, a file with +, a file with ×, a circle with !.
enum YYAlertIcon {
    case tray, docPlus, docX, bang

    static func mark(for tone: YYAlertTone) -> YYAlertIcon {
        switch tone {
        case .note: .tray
        case .warn, .error: .bang
        }
    }
}

/// Stroke icon from the dialog sheet, 18 inside a 38 square.
private struct YYAlertGlyph: View {
    var kind: YYAlertIcon
    var ink: Color
    var wash: Color

    var body: some View {
        Glyph(kind: kind)
            .stroke(ink, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            .frame(width: 24, height: 24)
            .scaleEffect(YYUI.s(18) / 24)
            .frame(width: YYUI.s(38), height: YYUI.s(38))
            .background(wash, in: RoundedRectangle(cornerRadius: YYUI.s(12)))
    }

    private struct Glyph: Shape {
        var kind: YYAlertIcon

        nonisolated func path(in rect: CGRect) -> Path {
            let s = min(rect.width, rect.height) / 24
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: rect.minX + x * s, y: rect.minY + y * s)
            }
            var path = Path()
            switch kind {
            case .tray:
                path.move(to: p(5, 7)); path.addLine(to: p(19, 7))
                path.move(to: p(5, 7)); path.addLine(to: p(5, 19)); path.addLine(to: p(19, 19)); path.addLine(to: p(19, 7))
                path.move(to: p(9, 3)); path.addLine(to: p(15, 3))
            case .docPlus:
                document(&path, p)
                path.move(to: p(9, 13)); path.addLine(to: p(13, 13))
                path.move(to: p(11, 11)); path.addLine(to: p(11, 15))
            case .docX:
                document(&path, p)
                path.move(to: p(9, 11)); path.addLine(to: p(13, 15))
                path.move(to: p(13, 11)); path.addLine(to: p(9, 15))
            case .bang:
                path.addEllipse(in: CGRect(x: p(3, 3).x, y: p(3, 3).y, width: 18 * s, height: 18 * s))
                path.move(to: p(12, 7)); path.addLine(to: p(12, 13))
                path.move(to: p(12, 17)); path.addLine(to: p(12, 17.5))
            }
            return path
        }

        private nonisolated func document(_ path: inout Path, _ p: (CGFloat, CGFloat) -> CGPoint) {
            path.move(to: p(4, 5))
            path.addLine(to: p(14, 5))
            path.addLine(to: p(18, 9))
            path.addLine(to: p(18, 19))
            path.addLine(to: p(4, 19))
            path.closeSubpath()
        }
    }
}

/// Return confirms a card that has no text field. A field uses its own submit.
private struct DefaultShortcut: ViewModifier {
    var on: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if on { content.keyboardShortcut(.defaultAction) } else { content }
    }
}

/// A short paper card, as the dialog sheet draws it: 320 wide, a 38 icon, title, one sentence, pills at the lower right.
struct YYDialogCard: View {
    var tone: YYAlertTone
    var icon: YYAlertIcon?
    var title: String
    var message: String = ""
    var field: Binding<String>?
    var prompt: String = ""
    var secondaryTitle: String?
    var primaryTitle: String
    var onSecondary: () -> Void = {}
    var onPrimary: () -> Void
    /// One button filling the row, as 回到书架 does. Otherwise the pills sit at the lower right.
    var wide = false
    /// The card sits in its own window: the window is the paper, so no second rounding or shadow.
    var panel = false
    /// The action deletes or disconnects: the button is red and Return doesn't press it.
    var destructive = false
    @FocusState private var focused: Bool
    /// On the phone the two pills share the row. On the Mac they sit at the lower right.
    private var phoneWide: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            YYAlertGlyph(kind: icon ?? YYAlertIcon.mark(for: tone), ink: tone.ink, wash: tone.wash)
            Text(title)
                .font(YYUI.font(15, .semibold))
                .foregroundStyle(YYColor.t1)
                .padding(.top, YYUI.s(12))
            if !message.isEmpty {
                Text(message)
                    .font(YYUI.font(12.5))
                    .foregroundStyle(YYColor.t2)
                    .lineSpacing(YYUI.s(12.5) * 0.6)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, YYUI.s(4))
            }
            if let field {
                TextField("", text: field, prompt: Text(prompt).foregroundStyle(YYColor.t3))
                    .textFieldStyle(.plain)
                    .font(YYUI.font(13))
                    .focused($focused)
                    .padding(.horizontal, YYUI.s(12))
                    .frame(height: YYUI.s(34))
                    .background(YYColor.card, in: RoundedRectangle(cornerRadius: YYUI.s(10)))
                    .overlay(RoundedRectangle(cornerRadius: YYUI.s(10)).strokeBorder(YYColor.line, lineWidth: 0.5))
                    // The sheet tucks the field 6 into the sentence's 16 below it.
                    .padding(.top, message.isEmpty ? YYUI.s(12) : YYUI.s(10))
                    .onAppear { focused = true }
                    .onSubmit(onPrimary)
            }
            if wide {
                Button(primaryTitle, action: onPrimary)
                    .buttonStyle(YYButtonStyle(kind: .main, wide: true, height: 34))
                    .minimumScaleFactor(0.85)
                    .keyboardShortcut(.defaultAction)
                    .frame(maxWidth: .infinity)
                    .padding(.top, YYUI.s(16))
            } else {
                YYDialogButtonLayout(gap: YYUI.s(8), spread: phoneWide) {
                    if let secondaryTitle {
                        // 取消 beside a name being typed is red, as the phone's own prompts have it.
                        Button(secondaryTitle, action: onSecondary)
                            .buttonStyle(YYButtonStyle(kind: field != nil ? .danger : .plain, wide: phoneWide))
                            .minimumScaleFactor(0.85)
                            .keyboardShortcut(.cancelAction)
                    }
                    // Return in the field submits it; a default shortcut would run the action twice.
                    Button(primaryTitle, action: onPrimary)
                        .buttonStyle(YYButtonStyle(kind: destructive ? .danger : .main, wide: phoneWide))
                        .minimumScaleFactor(0.85)
                        .modifier(DefaultShortcut(on: field == nil && !destructive))
                }
                .frame(maxWidth: .infinity)
                .padding(.top, YYUI.s(16))
            }
        }
        .padding(.horizontal, YYUI.s(20))
        .padding(.top, YYUI.s(22))
        .padding(.bottom, YYUI.s(16))
        // The card is drawn 320 wide at the Mac's scale; on a phone, no wider than 340.
        #if os(iOS)
        .frame(maxWidth: min(YYUI.s(320), 340))
        #else
        .frame(width: YYUI.s(320))
        #endif
        .background {
            if panel {
                YYColor.bg
            } else {
                RoundedRectangle(cornerRadius: YYUI.s(18))
                    .fill(YYColor.bg)
                    .overlay(RoundedRectangle(cornerRadius: YYUI.s(18)).strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.28), radius: YYUI.s(30), y: YYUI.s(16))
            }
        }
    }
}

/// Dialog action row: splits 50/50 when both labels fit half the row (iOS), gives a longer
/// label the room it needs when both still fit on one line, and stacks vertically (primary on
/// top) when one row is too narrow (e.g. large Dynamic Type or two long localized labels).
private struct YYDialogButtonLayout: Layout {
    var gap: CGFloat
    var spread: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        if subviews.count == 1 {
            let ideal = subviews[0].sizeThatFits(.unspecified)
            guard let w = proposal.width, w.isFinite else { return ideal }
            return CGSize(width: max(0, w), height: ideal.height)
        }
        let s0 = subviews[0].sizeThatFits(.unspecified)
        let s1 = subviews[1].sizeThatFits(.unspecified)
        let rowW = s0.width + gap + s1.width
        let rowH = max(s0.height, s1.height)
        guard let w = proposal.width, w.isFinite else {
            return CGSize(width: rowW, height: rowH)
        }
        if rowW <= w {
            return CGSize(width: max(0, w), height: rowH)
        }
        return CGSize(width: max(0, w), height: s1.height + gap + s0.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        if subviews.count == 1 {
            let ideal = subviews[0].sizeThatFits(.unspecified)
            if spread {
                subviews[0].place(
                    at: CGPoint(x: bounds.minX, y: bounds.midY),
                    anchor: .leading,
                    proposal: .init(width: bounds.width, height: bounds.height)
                )
            } else {
                subviews[0].place(
                    at: CGPoint(x: bounds.maxX, y: bounds.midY),
                    anchor: .trailing,
                    proposal: .init(width: min(ideal.width, bounds.width), height: bounds.height)
                )
            }
            return
        }
        let s0 = subviews[0].sizeThatFits(.unspecified)
        let s1 = subviews[1].sizeThatFits(.unspecified)
        let avail = bounds.width
        if s0.width + gap + s1.width <= avail {
            if spread {
                let usable = max(0, avail - gap)
                let half = usable / 2
                let w0: CGFloat
                let w1: CGFloat
                if s0.width <= half && s1.width <= half {
                    w0 = half
                    w1 = half
                } else {
                    let extra = max(0, usable - s0.width - s1.width)
                    w0 = s0.width + extra / 2
                    w1 = max(0, usable - w0)
                }
                subviews[0].place(
                    at: CGPoint(x: bounds.minX, y: bounds.midY),
                    anchor: .leading,
                    proposal: .init(width: w0, height: bounds.height)
                )
                subviews[1].place(
                    at: CGPoint(x: bounds.maxX, y: bounds.midY),
                    anchor: .trailing,
                    proposal: .init(width: w1, height: bounds.height)
                )
            } else {
                subviews[1].place(
                    at: CGPoint(x: bounds.maxX, y: bounds.midY),
                    anchor: .trailing,
                    proposal: .init(width: s1.width, height: bounds.height)
                )
                subviews[0].place(
                    at: CGPoint(x: bounds.maxX - s1.width - gap, y: bounds.midY),
                    anchor: .trailing,
                    proposal: .init(width: s0.width, height: bounds.height)
                )
            }
        } else {
            // Stack vertically with the primary action on top and secondary/cancel below.
            subviews[1].place(
                at: CGPoint(x: bounds.midX, y: bounds.minY),
                anchor: .top,
                proposal: .init(width: avail, height: s1.height)
            )
            subviews[0].place(
                at: CGPoint(x: bounds.midX, y: bounds.minY + s1.height + gap),
                anchor: .top,
                proposal: .init(width: avail, height: s0.height)
            )
        }
    }
}

/// Dims the window behind a paper card. A tap beside the card is cancel.
struct YYDialogScrim<Content: View>: View {
    var dismiss: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.18).ignoresSafeArea().onTapGesture(perform: dismiss)
            content()
                #if os(iOS)
                .padding(.horizontal, 24)
                #endif
                // The scrim fades in; the card comes up from a touch smaller with it.
                .yyPopOnAppear(from: .center)
        }
    }
}

extension View {
    /// One sentence on the paper card instead of a system alert. 知道了 unless named otherwise.
    func yyNotice(_ title: String, message: String, tone: YYAlertTone = .error, isPresented: Binding<Bool>,
                  secondaryTitle: String? = nil, primaryTitle: String = String(localized: "知道了"),
                  onPrimary: (() -> Void)? = nil) -> some View {
        overlay {
            if isPresented.wrappedValue {
                YYDialogScrim(dismiss: { isPresented.wrappedValue = false }) {
                    YYDialogCard(
                        tone: tone, title: title, message: message,
                        secondaryTitle: secondaryTitle, primaryTitle: primaryTitle,
                        onSecondary: { isPresented.wrappedValue = false },
                        onPrimary: {
                            isPresented.wrappedValue = false
                            onPrimary?()
                        }
                    )
                }
            }
        }
        .animation(.easeOut(duration: 0.15), value: isPresented.wrappedValue)
    }

    /// Asks before something is deleted, cleared or disconnected. Set `pending` and it shows;
    /// the red button runs the action. The Mac draws the paper card, the phone its own alert.
    func yyConfirm(_ pending: Binding<YYConfirm?>) -> some View {
        modifier(YYConfirmModifier(pending: pending))
    }

    /// 新建合集, 重命名: still a dialog of its own (it was `.alert`), drawn as the small paper from the sheet.
    func yyPrompt(_ title: String, message: String = "", text: Binding<String>, prompt: String, isPresented: Binding<Bool>, confirm: String, onConfirm: @escaping () -> Void) -> some View {
        let card = YYDialogCard(
            tone: .note, icon: .tray, title: title, message: message, field: text, prompt: prompt,
            secondaryTitle: String(localized: "取消"), primaryTitle: confirm,
            onSecondary: { isPresented.wrappedValue = false },
            onPrimary: onConfirm,
            panel: {
                #if os(macOS)
                true
                #else
                false
                #endif
            }()
        )
        #if os(macOS)
        return sheet(isPresented: isPresented) {
            card
                .yyPresentationSizingFitted()
                .paperWindow()
        }
        #else
        return overlay {
            if isPresented.wrappedValue {
                YYDialogScrim(dismiss: { isPresented.wrappedValue = false }) { card }
            }
        }
        .animation(.easeOut(duration: 0.15), value: isPresented.wrappedValue)
        #endif
    }

    /// The book could not be opened: the card on this window, and no reader window.
    /// On the Mac only the key window draws it, so the shelf and a book don't both.
    func bookBlocked(_ library: Library, reimport: @escaping () -> Void) -> some View {
        modifier(BookBlockedModifier(library: library, reimport: reimport))
    }

    /// A paper sheet: no system title bar, the header and × are the window's own.
    @ViewBuilder func paperWindow() -> some View {
        #if os(macOS)
        toolbar(.hidden, for: .windowToolbar)
            .presentationBackground(YYColor.bg)
            .presentationCornerRadius(YYUI.s(18))
            .yyPresentationSizingFitted()
            .background(DialogChrome())
            .environment(\.yyButtonOnPaper, false)
        #else
        presentationBackground(YYColor.bg)
            .presentationCornerRadius(YYUI.s(18))
            .environment(\.yyButtonOnPaper, false)
        #endif
    }
}

/// What a red button is about to do: what goes, what stays, and the word on the button.
struct YYConfirm: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var button: String
    var action: () -> Void
}

private struct YYConfirmModifier: ViewModifier {
    @Binding var pending: YYConfirm?

    func body(content: Content) -> some View {
        #if os(macOS)
        content.sheet(item: $pending) { c in
            YYDialogCard(
                tone: .error, icon: .bang, title: c.title, message: c.message,
                secondaryTitle: String(localized: "取消"), primaryTitle: c.button,
                onSecondary: { pending = nil },
                onPrimary: {
                    pending = nil
                    c.action()
                },
                panel: true, destructive: true
            )
            .yyPresentationSizingFitted()
            .paperWindow()
        }
        #else
        content.alert(pending?.title ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { c in
            Button(c.button, role: .destructive) {
                pending = nil
                c.action()
            }
            Button(String(localized: "取消"), role: .cancel) { pending = nil }
        } message: { c in
            Text(c.message)
        }
        #endif
    }
}

private struct BookBlockedModifier: ViewModifier {
    @Bindable var library: Library
    var reimport: () -> Void
    #if os(macOS)
    @State private var key = false
    #endif

    func body(content: Content) -> some View {
        content
            #if os(macOS)
            .background(KeyWatch(key: $key))
            #endif
            .overlay {
                if shows, let blocked = library.blocked {
                    YYDialogScrim(dismiss: { library.blocked = nil }) {
                        YYDialogCard(
                            tone: .error,
                            icon: blocked.reimport ? .docPlus : .docX,
                            title: blocked.title,
                            message: blocked.message,
                            secondaryTitle: blocked.reimport ? String(localized: "暂不处理") : nil,
                            primaryTitle: blocked.reimport ? String(localized: "重新导入…") : String(localized: "回到书架"),
                            onSecondary: { library.blocked = nil },
                            onPrimary: {
                                let again = blocked.reimport
                                library.blocked = nil
                                if again { reimport() }
                            },
                            wide: !blocked.reimport
                        )
                    }
                }
            }
            .animation(.easeOut(duration: 0.15), value: library.blocked != nil)
    }

    private var shows: Bool {
        #if os(macOS)
        key
        #else
        true
        #endif
    }
}

#if os(macOS)
/// Takes the system title bar off a small dialog, so the paper is the window.
struct DialogChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { Self.tidy(view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        Self.tidy(view.window)
    }

    static func tidy(_ window: NSWindow?) {
        guard let window else { return }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.styleMask.insert(.fullSizeContentView)
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.standardWindowButton(.closeButton)?.superview?.isHidden = true
        // The paper colour, light or dark with the window.
        window.backgroundColor = NSColor(YYColor.bg)
        window.isMovableByWindowBackground = true
    }
}

/// Sizes a Mac sheet window to the paper. Fitted sizing follows a scroll view and
/// clips the header and footer; this sets the window to the measured paper.
struct MacPaperSize: NSViewRepresentable {
    var width: CGFloat
    var height: CGFloat

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let width = width, height = height
        guard width > 80, height > 80, height < 920 else { return }
        DispatchQueue.main.async {
            guard let window = view.window, window.isVisible, !window.inLiveResize else { return }
            let now = window.contentView?.bounds.size ?? .zero
            guard abs(now.width - width) > 1 || abs(now.height - height) > 1 else { return }
            window.setContentSize(NSSize(width: width, height: height))
        }
    }
}

/// Whether this view's window is the key window. Reported again once the view
/// actually sits in a window — attaching can happen before that, and a missed
/// report would leave the card hidden.
private struct KeyWatch: NSViewRepresentable {
    @Binding var key: Bool

    func makeNSView(context: Context) -> NSView {
        let view = KeyView()
        let key = $key
        view.onKey = { key.wrappedValue = $0 }
        context.coordinator.watch(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        let key = $key
        (view as? KeyView)?.onKey = { key.wrappedValue = $0 }
        context.coordinator.watch(view, syncNow: false)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class KeyView: NSView {
        var onKey: ((Bool) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onKey?(window?.isKeyWindow == true)
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        var tokens: [NSObjectProtocol] = []
        weak var view: NSView?
        private var lastKey: Bool?

        /// The window went away: stop hearing about key windows for it.
        func stop() {
            for token in tokens { NotificationCenter.default.removeObserver(token) }
            tokens = []
        }

        private func ping() {
            guard let view else { return }
            let next = view.window?.isKeyWindow == true
            guard lastKey != next else { return }
            lastKey = next
            (view as? KeyView)?.onKey?(next)
        }

        func watch(_ view: NSView, syncNow: Bool = true) {
            self.view = view
            if syncNow { ping() }
            guard tokens.isEmpty else { return }
            tokens = [
                NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
                    let senderID = (note.object as AnyObject?).map(ObjectIdentifier.init)
                    MainActor.assumeIsolated {
                        guard let self, let w = self.view?.window, senderID == ObjectIdentifier(w) else { return }
                        self.ping()
                    }
                },
                NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] note in
                    let senderID = (note.object as AnyObject?).map(ObjectIdentifier.init)
                    MainActor.assumeIsolated {
                        guard let self, let w = self.view?.window, senderID == ObjectIdentifier(w) else { return }
                        self.ping()
                    }
                },
            ]
            Task { [weak self] in self?.ping() }
        }
    }
}

/// Interactive drag handle for resizing right-hand inspector and reader panels on macOS.
/// Uses global screen coordinates so resizing never oscillates with the moving panel origin,
/// locks the resize cursor during drag, and resets to `defaultWidth` on double-click.
struct YYResizeHandle: View {
    enum Chrome {
        /// Sits on a full-height 0.5pt column divider (e.g. Settings inspector).
        case divider
        /// Sits in the gutter beside a floating card (e.g. Reader / PDF side panel).
        case floatingCard
    }

    @Binding var width: Double
    var minWidth: Double
    var maxWidth: Double
    var defaultWidth: Double
    var chrome: Chrome = .floatingCard

    @State private var hovering = false
    @State private var dragging = false
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.all.first { $0.id == tintID } ?? .byDefault }

    private var active: Bool { hovering || dragging }

    var body: some View {
        let clampedMax = max(minWidth, maxWidth)
        ZStack {
            switch chrome {
            case .divider:
                Rectangle()
                    .fill(active ? tint.accent.opacity(dragging ? 0.65 : 0.4) : YYColor.line)
                    .frame(width: active ? 1.5 : 0.5)
                    .frame(maxHeight: .infinity)
            case .floatingCard:
                Capsule()
                    .fill(dragging ? tint.accent.opacity(0.75) : YYColor.t3.opacity(hovering ? 0.42 : 0))
                    .frame(width: 3.5, height: dragging ? 44 : 32)
            }
        }
        .frame(width: chrome == .divider ? 9 : 11)
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
        .animation(YYMotion.quick, value: hovering)
        .animation(YYMotion.quick, value: dragging)
        .overlay {
            ResizeStripRepresentable(
                currentWidth: min(max(width, minWidth), clampedMax),
                minWidth: minWidth,
                maxWidth: clampedMax,
                onHover: { hovering = $0 },
                onDragState: { dragging = $0 },
                onResize: { width = $0 },
                onReset: {
                    withAnimation(YYMotion.layout) {
                        width = min(max(defaultWidth, minWidth), clampedMax)
                    }
                }
            )
        }
        .help(Text("拖动调整宽度，双击恢复默认"))
        .accessibilityLabel(Text("调整面板宽度"))
    }
}

private struct ResizeStripRepresentable: NSViewRepresentable {
    var currentWidth: Double
    var minWidth: Double
    var maxWidth: Double
    var onHover: (Bool) -> Void
    var onDragState: (Bool) -> Void
    var onResize: (Double) -> Void
    var onReset: () -> Void

    func makeNSView(context: Context) -> StripView {
        let v = StripView()
        update(v)
        return v
    }

    func updateNSView(_ nsView: StripView, context: Context) {
        update(nsView)
    }

    private func update(_ v: StripView) {
        v.currentWidth = currentWidth
        v.minWidth = minWidth
        v.maxWidth = maxWidth
        v.onHover = onHover
        v.onDragState = onDragState
        v.onResize = onResize
        v.onReset = onReset
    }

    final class StripView: NSView {
        var currentWidth: Double = 300
        var minWidth: Double = 250
        var maxWidth: Double = 520
        var onHover: ((Bool) -> Void)?
        var onDragState: ((Bool) -> Void)?
        var onResize: ((Double) -> Void)?
        var onReset: (() -> Void)?

        private var tracking: NSTrackingArea?
        private var startScreenX: CGFloat = 0
        private var startWidth: Double = 300
        private var isDragging = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func cursorUpdate(with event: NSEvent) {
            NSCursor.resizeLeftRight.set()
        }

        override func mouseEntered(with event: NSEvent) {
            onHover?(true)
            NSCursor.resizeLeftRight.set()
        }

        override func mouseExited(with event: NSEvent) {
            if !isDragging { onHover?(false) }
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                onReset?()
                return
            }
            isDragging = true
            startScreenX = NSEvent.mouseLocation.x
            startWidth = currentWidth
            onDragState?(true)
            NSCursor.resizeLeftRight.push()
        }

        override func mouseDragged(with event: NSEvent) {
            guard isDragging else { return }
            let delta = Double(NSEvent.mouseLocation.x - startScreenX)
            let clamped = min(max(startWidth - delta, minWidth), max(minWidth, maxWidth))
            onResize?(clamped.rounded())
        }

        override func mouseUp(with event: NSEvent) {
            guard isDragging else { return }
            isDragging = false
            NSCursor.pop()
            onDragState?(false)
            if let winPt = window?.mouseLocationOutsideOfEventStream {
                let pt = convert(winPt, from: nil)
                if !bounds.contains(pt) { onHover?(false) }
            }
        }
    }
}

// MARK: - Inline Floating Menu Card & Anchoring (macOS)

/// Arrowless inline floating menu card matching 书伴's display-mode / permission dropdowns:
/// 12pt rounded `YYColor.card` surface, hairline ring, and warm soft elevation shadow.
struct YYInlineMenuCard<Content: View>: View {
    let width: CGFloat
    var padding: CGFloat = 5
    @ViewBuilder let content: () -> Content

    @Environment(\.colorScheme) private var scheme
    @AppStorage(EInk.key) private var eink = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            content()
        }
        .padding(padding)
        .frame(width: width)
        .background(YYColor.card, in: .rect(cornerRadius: 12))
        .ring(YYColor.line, radius: 12)
        .shadow(
            color: eink ? .clear : (scheme == .dark ? .black.opacity(0.54) : Color(yy: YYRGBA(30, 24, 16, 0.14))),
            radius: eink ? 0 : 18,
            y: eink ? 0 : 7
        )
        .environment(\.yyButtonOnPaper, false)
    }
}

enum YYInlineMenuAlignment: Sendable {
    case centered
    case trailing
}

enum YYInlineMenuGeometry {
    /// Computes the top-left origin of an inline floating card anchored below `triggerRect`
    /// inside `containerSize`, clamped cleanly within `edgeMargin`.
    nonisolated static func cardOrigin(
        triggerRect: CGRect,
        cardWidth: CGFloat,
        containerSize: CGSize,
        alignment: YYInlineMenuAlignment,
        gap: CGFloat = 6,
        edgeMargin: CGFloat = 10,
        fallbackOrigin: CGPoint
    ) -> CGPoint {
        let maxX = max(edgeMargin, containerSize.width - cardWidth - edgeMargin)
        guard triggerRect.width > 0, triggerRect.height > 0 else {
            return CGPoint(
                x: min(max(edgeMargin, fallbackOrigin.x), maxX),
                y: max(edgeMargin, fallbackOrigin.y)
            )
        }
        let rawX: CGFloat = switch alignment {
        case .centered:
            triggerRect.midX - cardWidth / 2
        case .trailing:
            triggerRect.maxX - cardWidth
        }
        return CGPoint(
            x: min(max(edgeMargin, rawX), maxX),
            y: max(edgeMargin, triggerRect.maxY + gap)
        )
    }
}

/// Weak handle to a backing `NSView`, used to convert trigger frames across NSToolbar / SwiftUI
/// container boundaries and to hit-test outside clicks without double-toggling the trigger.
final class YYViewBox {
    weak var view: NSView?

    /// Expresses `self.view`'s frame in `container`'s top-left SwiftUI coordinate space.
    func frameInContainer(_ container: NSView?) -> CGRect {
        guard let view, let container,
              let vWin = view.window, let cWin = container.window, vWin === cWin,
              view.bounds.width > 0, view.bounds.height > 0,
              container.bounds.height > 0 else { return .zero }
        let inWindow = view.convert(view.bounds, to: nil)
        let inContainer = container.convert(inWindow, from: nil)
        let y = container.isFlipped
            ? inContainer.minY
            : container.bounds.height - inContainer.maxY
        return CGRect(x: inContainer.minX, y: y, width: inContainer.width, height: inContainer.height)
    }

    /// True when `windowPoint` (in `NSWindow` coordinates) lies inside `self.view`.
    func contains(windowPoint: NSPoint, in window: NSWindow?) -> Bool {
        guard let view, let vWin = view.window, vWin === window else { return false }
        let local = view.convert(windowPoint, from: nil)
        return view.bounds.contains(local)
    }
}

/// Passive background probe that records its underlying `NSView` into `box` without intercepting hits.
struct YYViewAnchor: NSViewRepresentable {
    let box: YYViewBox

    func makeNSView(context: Context) -> ProbeView {
        let v = ProbeView()
        v.box = box
        box.view = v
        return v
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.box = box
        box.view = nsView
    }

    final class ProbeView: NSView {
        weak var box: YYViewBox?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            box?.view = self
        }

        override func layout() {
            super.layout()
            box?.view = self
        }
    }
}

/// Local event & window-focus monitor mounted while an inline menu card is open.
/// Handles Escape dismissal, outside clicks (consuming clicks inside the content backdrop while
/// letting toolbar / sidebar clicks pass straight through), and key-window resignation.
private struct YYInlineMenuDismissMonitor: NSViewRepresentable {
    let overlayBox: YYViewBox
    let triggerBox: YYViewBox
    let cardBox: YYViewBox
    let respectTitlebar: Bool
    let onDismiss: () -> Void

    func makeNSView(context: Context) -> Host {
        let h = Host()
        update(h)
        return h
    }

    func updateNSView(_ nsView: Host, context: Context) {
        update(nsView)
    }

    static func dismantleNSView(_ nsView: Host, coordinator: ()) {
        nsView.teardown()
    }

    private func update(_ h: Host) {
        h.overlayBox = overlayBox
        h.triggerBox = triggerBox
        h.cardBox = cardBox
        h.respectTitlebar = respectTitlebar
        h.onDismiss = onDismiss
    }

    final class Host: NSView {
        var overlayBox: YYViewBox?
        var triggerBox: YYViewBox?
        var cardBox: YYViewBox?
        var respectTitlebar = false
        var onDismiss: (() -> Void)?

        nonisolated(unsafe) private var monitor: Any?
        nonisolated(unsafe) private var resignObserver: NSObjectProtocol?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            teardown()
            guard let window else { return }
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.onDismiss?() }
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                let eventType = event.type
                let keyCode = eventType == .keyDown ? event.keyCode : 0
                let location = event.locationInWindow
                let consume = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let window = self.window else { return false }
                    if eventType == .keyDown {
                        guard event.window === window, keyCode == 53 else { return false }
                        self.onDismiss?()
                        return true
                    }
                    // Click in another window: dismiss and pass through.
                    guard event.window === window else {
                        self.onDismiss?()
                        return false
                    }
                    if self.cardBox?.contains(windowPoint: location, in: window) == true {
                        return false
                    }
                    if eventType == .leftMouseDown,
                       self.triggerBox?.contains(windowPoint: location, in: window) == true {
                        return false
                    }
                    let inOverlay = self.overlayBox?.contains(windowPoint: location, in: window) == true
                    let shouldConsume = inOverlay && (!self.respectTitlebar || window.contentLayoutRect.contains(location))
                    self.onDismiss?()
                    return shouldConsume
                }
                return consume ? nil : event
            }
        }

        func teardown() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            resignObserver = nil
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        }
    }
}

/// Reusable arrowless inline floating menu overlay anchored to a `YYViewBox` trigger.
struct YYInlineMenuOverlay<MenuContent: View>: View {
    let isPresented: Bool
    let cardWidth: CGFloat
    let alignment: YYInlineMenuAlignment
    var gap: CGFloat = 6
    var edgeMargin: CGFloat = 10
    var fallbackOrigin: CGPoint = CGPoint(x: 10, y: 52)
    var respectTitlebar: Bool = false
    let triggerBox: YYViewBox
    let overlayBox: YYViewBox
    @Binding var triggerRect: CGRect
    let onDismiss: () -> Void
    @ViewBuilder let menu: (CGFloat) -> MenuContent

    @State private var containerSize: CGSize = .zero
    @State private var cardBox = YYViewBox()

    private var scaleAnchor: UnitPoint {
        switch alignment {
        case .centered: .top
        case .trailing: .topTrailing
        }
    }

    var body: some View {
        let effectiveWidth = containerSize.width > 0
            ? min(cardWidth, max(180, containerSize.width - edgeMargin * 2))
            : cardWidth
        let origin = YYInlineMenuGeometry.cardOrigin(
            triggerRect: triggerRect,
            cardWidth: effectiveWidth,
            containerSize: containerSize,
            alignment: alignment,
            gap: gap,
            edgeMargin: edgeMargin,
            fallbackOrigin: fallbackOrigin
        )

        ZStack(alignment: .topLeading) {
            Color.clear
                .background(YYViewAnchor(box: overlayBox))
                .allowsHitTesting(false)

            if isPresented {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { onDismiss() }
                    .background(
                        YYInlineMenuDismissMonitor(
                            overlayBox: overlayBox,
                            triggerBox: triggerBox,
                            cardBox: cardBox,
                            respectTitlebar: respectTitlebar,
                            onDismiss: onDismiss
                        )
                    )
            }

            // Place transition on the card itself (before outer padding) so scaling pivots around
            // the card's own anchor edge instead of drifting horizontally across the window.
            ZStack(alignment: .topLeading) {
                Color.clear
                if isPresented {
                    menu(effectiveWidth)
                        .background(YYViewAnchor(box: cardBox))
                        .transition(
                            YYMotion.reduce
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: 0.95, anchor: scaleAnchor))
                        )
                }
            }
            .padding(.leading, origin.x)
            .padding(.top, origin.y)
            .allowsHitTesting(isPresented)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            containerSize = size
            if isPresented {
                let updated = triggerBox.frameInContainer(overlayBox.view)
                if updated.width > 0 { triggerRect = updated }
            }
        }
        .onChange(of: isPresented) { _, shown in
            if shown {
                let updated = triggerBox.frameInContainer(overlayBox.view)
                if updated.width > 0 { triggerRect = updated }
            }
        }
        .animation(YYMotion.quick, value: isPresented)
        .allowsHitTesting(isPresented)
    }
}
#endif
