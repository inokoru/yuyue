import SwiftUI

/// 液态玻璃效果, one switch for the whole app (设置 · 外观 on the Mac, 我的 · 外观 on the phone):
/// everything that floats — capsules, tool capsules, the tabs along the top of 设置 — in the
/// system's Liquid Glass, or our own: frosted, with a soft pad under what's
/// chosen. Systems before 26 have no Liquid Glass and always get ours.
enum LiquidGlass {
    static let key = "appearance.liquidGlass"

    static var supported: Bool {
        if #available(macOS 26, iOS 26, *) { true } else { false }
    }

    /// The switch, and the system can do it.
    static var on: Bool {
        supported && (UserDefaults.standard.object(forKey: key) as? Bool ?? false)
    }
}

/// Shared visibility preference for the floating bottom 播放条 (`appearance.nowPlayingBar`, default on).
enum NowPlayingBarPrefs {
    static let key = "appearance.nowPlayingBar"
}

/// Pure frosted milk-white capsule glass: top-to-bottom luminous milk-glass lighting gradient
/// over ultraThinMaterial, 0.75pt hairline border, 1pt top specular inner rim, and diffuse floating shadow.
struct NowPlayingCapsuleGlass: ViewModifier {
    let eink: Bool
    @Environment(\.colorScheme) private var scheme
    @AppStorage(LiquidGlass.key) private var liquidChosen = false

    private var usesLiquid: Bool {
        if #available(macOS 26, iOS 26, *) { return !eink && liquidChosen }
        return false
    }

    func body(content: Content) -> some View {
        let hairline: Color = scheme == .dark
            ? Color.white.opacity(0.14)
            : Color.black.opacity(0.085)
        let tintWash: Color = scheme == .dark
            ? Color(red: 34 / 255, green: 35 / 255, blue: 39 / 255).opacity(0.50)
            : Color.white.opacity(0.65)
        let topGlass = scheme == .dark
            ? Color(red: 50 / 255, green: 51 / 255, blue: 58 / 255).opacity(0.84)
            : Color.white.opacity(0.96)
        let bottomGlass = scheme == .dark
            ? Color(red: 34 / 255, green: 35 / 255, blue: 39 / 255).opacity(0.86)
            : Color.white.opacity(0.88)

        content
            .background {
                if !eink && !usesLiquid {
                    Capsule().fill(
                        LinearGradient(
                            colors: [topGlass, bottomGlass],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
            .clipShape(Capsule())
            .yyGlass(
                Capsule(),
                fill: eink ? YYColor.card : .clear,
                line: eink ? YYColor.line : hairline,
                material: .ultraThinMaterial,
                shadow: scheme == .dark ? 0.44 : 0.095,
                radius: scheme == .dark ? 14 : 11,
                y: scheme == .dark ? 6 : 4,
                tint: tintWash,
                interactive: true,
                liquid: !eink
            )
            .overlay {
                if !eink {
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(scheme == .dark ? 0.18 : 0.98),
                                    Color.clear,
                                ],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: 1.0
                        )
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Subtle 3-bar accent micro-waveform (static on 墨水屏 / Reduce Motion / paused).
struct NowPlayingMicroWave: View {
    let playing: Bool
    let accent: Color
    let eink: Bool
    @State private var phase = false

    private var animateWave: Bool { playing && !eink && !YYMotion.reduce }

    var body: some View {
        HStack(alignment: .center, spacing: 2.0) {
            bar(height: animateWave ? (phase ? 8.8 : 3.2) : (playing ? 5.6 : 3.0), duration: 0.72)
            bar(height: animateWave ? (phase ? 3.5 : 9.2) : (playing ? 8.4 : 4.6), duration: 0.58)
            bar(height: animateWave ? (phase ? 8.2 : 3.8) : (playing ? 4.8 : 3.0), duration: 0.84)
        }
        .frame(height: 9.5)
        .onAppear { if animateWave { phase = true } }
        .onChange(of: animateWave) { _, on in phase = on }
        .accessibilityHidden(true)
    }

    private func bar(height: CGFloat, duration: Double) -> some View {
        Capsule()
            .fill(eink ? YYColor.t1 : accent)
            .frame(width: 1.8, height: height)
            .animation(
                animateWave
                    ? .easeInOut(duration: duration).repeatForever(autoreverses: true)
                    : .easeOut(duration: 0.18),
                value: phase
            )
    }
}

extension YYPaper {
    /// 墨水屏: no glass, no shadow, no animation.
    var isEink: Bool { id == YYPaper.eink.id }
}

extension View {
    /// The glass under something that floats. Off, or before 26, our frost: `fill`
    /// over the material, a soft shadow, a hairline. `liquid: false` keeps the frost whatever the
    /// switch says (墨水屏 has no glass).
    func yyGlass(
        _ shape: some Shape,
        fill: Color,
        line: Color? = nil,
        material: Material = .regularMaterial,
        shadow: Double = 0.08, radius: CGFloat = 12, y: CGFloat = 4,
        tint: Color? = nil,
        interactive: Bool = false,
        liquid: Bool = true
    ) -> some View {
        modifier(YYGlass(shape: shape, fill: fill, line: line, material: material, shadow: shadow, radius: radius,
                         y: y, tint: tint, interactive: interactive, allowed: liquid))
    }
}

private struct YYGlass<S: Shape>: ViewModifier {
    let shape: S
    let fill: Color
    let line: Color?
    let material: Material
    let shadow: Double, radius: CGFloat, y: CGFloat
    let tint: Color?
    let interactive: Bool
    let allowed: Bool
    @AppStorage(LiquidGlass.key) private var chosen = false
    @AppStorage(EInk.key) private var eink = false

    private var usesLiquidGlass: Bool {
        if #available(macOS 26, iOS 26, *) {
            return !eink && chosen && allowed
        }
        return false
    }

    func body(content: Content) -> some View {
        // Keep `content` outside all conditionals so toggling `allowed` (e.g. leaving 铅纸 while
        // previewing a custom paper) or Liquid Glass never resets child `@State` or open popovers.
        content
            .background {
                if eink {
                    ZStack {
                        shape.fill(YYColor.card)
                        shape.fill(fill)
                    }
                } else if usesLiquidGlass, #available(macOS 26, iOS 26, *) {
                    Color.clear.glassEffect(glass, in: shape)
                } else {
                    ZStack {
                        // Like CSS box-shadow: one shadow, drawn only outside the shape. Put on the glass
                        // itself it would come twice (fill and material) and show through the frost.
                        shape.fill(.black)
                            .shadow(color: .black.opacity(shadow), radius: radius, y: y)
                            .mask {
                                Rectangle().padding(-(radius * 3 + abs(y)))
                                    .overlay(shape.blendMode(.destinationOut))
                                    .compositingGroup()
                            }
                        shape.fill(fill)
                            .background(material, in: shape)
                    }
                }
            }
            .overlay {
                if eink {
                    shape.stroke(line ?? YYColor.line, lineWidth: 0.75)
                } else if !usesLiquidGlass, let line {
                    shape.stroke(line, lineWidth: 0.5)
                }
            }
    }

    @available(macOS 26, iOS 26, *)
    private var glass: Glass {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        return interactive ? glass.interactive() : glass
    }
}

extension View {
    /// A card that floats over the page: the selection card, notes and recaps over
    /// the text, the book menu, the side panel. Liquid Glass with a wash of the card colour, so
    /// the words on it stay easy to read over the page; off or before 26, a white card and its
    /// float shadow; on 墨水屏, flat card with a border and no shadow.
    func yyFloatCard(_ shape: some Shape, shadow: [YYShadowLayer]) -> some View {
        modifier(YYFloatCard(shape: shape, shadow: shadow))
    }
}

private struct YYFloatCard<S: Shape>: ViewModifier {
    let shape: S
    let shadow: [YYShadowLayer]
    @AppStorage(LiquidGlass.key) private var chosen = false
    @AppStorage(EInk.key) private var eink = false

    func body(content: Content) -> some View {
        let card = content.environment(\.yyButtonOnPaper, false)
        if eink {
            card
                .background(YYColor.card, in: shape)
                .overlay { shape.stroke(YYColor.line, lineWidth: 0.75) }
        } else if chosen, #available(macOS 26, iOS 26, *) {
            card.glassEffect(.regular.tint(YYColor.card.opacity(0.6)), in: shape)
        } else {
            card
                .background(YYColor.card, in: shape)
                // One shadow for the card, not one under every line of text.
                .compositingGroup()
                .yyShadow(shadow)
        }
    }
}

extension View {
    /// macOS 26 and iOS 26 fade whatever scrolls under a bar; here it shouldn't.
    @ViewBuilder func noScrollEdgeFade() -> some View {
        if #available(macOS 26, iOS 26, *) {
            scrollEdgeEffectHidden(true, for: .vertical)
        } else {
            self
        }
    }
}

#if os(macOS)

/// Shared sizing for floating macOS reader topbar capsules (calibrated to 36pt height
/// with 15.5–18pt optical icon balance and 4pt vertical glass rim).
enum MacToolbar {
    static let capsuleHeight: CGFloat = 36
    static let capsulePadX: CGFloat = 4
    static let toolWidth: CGFloat = 32
    static let toolHeight: CGFloat = 28
    static let toolSpacing: CGFloat = 2
}

/// Hairline vertical separator inside a macOS tool capsule dividing reading actions
/// from side-panel and overflow controls.
struct GlassToolDivider: View {
    let color: Color

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(width: 1, height: 14)
            .padding(.horizontal, 3)
            .accessibilityHidden(true)
    }
}

/// A tool in a tool capsule, 32 × 28 inside a 36pt pill: what's open is in `accent` on a soft
/// pad of it. Both `symbol` and `asset` nil is a Latin "Aa".
struct GlassTool: View {
    let title: String
    var symbol: String? = nil
    var asset: String? = nil
    let help: String
    let on: Bool
    var loading: Bool = false
    var loadingText: String? = nil
    let accent: Color
    let soft: Color
    let ink: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let showInlineText = loading && !(loadingText ?? "").isEmpty
        Button(action: action) {
            Group {
                if loading {
                    HStack(spacing: 4.5) {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(accent)
                        if let loadingText, !loadingText.isEmpty {
                            Text(loadingText)
                                .font(.yy(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(accent)
                                .lineLimit(1)
                                .fixedSize()
                                .contentTransition(.numericText())
                        }
                    }
                    .padding(.horizontal, showInlineText ? 8 : 0)
                } else if let asset {
                    Image(asset)
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .frame(width: 18, height: 18)
                } else if let symbol {
                    // A label, not a bare image: in the window's toolbar the capsule becomes one
                    // item, and only a button's own title survives as what VoiceOver reads.
                    Label(title, systemImage: symbol).labelStyle(.iconOnly).font(.yy(size: 15.5, weight: .medium))
                        // A tool whose icon changes (朗读 ⇄ 暂停) turns one into the other.
                        .contentTransition(.symbolEffect(.replace))
                        .animation(YYMotion.quick, value: symbol)
                } else {
                    Text("Aa").font(.yy(size: 14, weight: .semibold))
                }
            }
            .foregroundStyle(on ? accent : ink.opacity(hovering ? 1.0 : 0.82))
            .frame(minWidth: MacToolbar.toolWidth, minHeight: MacToolbar.toolHeight, maxHeight: MacToolbar.toolHeight)
            .background(on ? soft : (hovering ? ink.opacity(0.06) : .clear), in: .capsule)
            .animation(YYMotion.quick, value: on)
            .animation(YYMotion.quick, value: loading)
            .animation(YYMotion.quick, value: hovering)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(help)
    }
}

/// 书架 at the top left, the system's own toolbar button in Liquid Glass, or a
/// frosted capsule aligned to the 36pt topbar height.
struct ShelfButtonToolbar: ToolbarContent {
    let liquid: Bool
    let ink: Color
    let glass: Color
    let line: Color
    /// 书架, or 播客 in an episode's window: where the button goes back to.
    var title = String(localized: "书架")
    let open: () -> Void

    var body: some ToolbarContent {
        if liquid {
            ToolbarItem(placement: .navigation) {
                Button(action: open) {
                    Label(title, systemImage: "chevron.left").labelStyle(.titleAndIcon)
                }
                .help(String(localized: "回到\(title)"))
            }
        } else {
            ToolbarItem(placement: .navigation) {
                FrostedShelfButton(title: title, ink: ink, glass: glass, line: line, action: open)
            }
            .withoutGlass()
        }
    }
}

private struct FrostedShelfButton: View {
    let title: String
    let ink: Color
    let glass: Color
    let line: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left").font(.yy(size: 12.5, weight: .semibold))
                Text(title).font(.yy(size: 13, weight: .medium))
            }
            .foregroundStyle(ink.opacity(hovering ? 1.0 : 0.88))
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .frame(height: MacToolbar.capsuleHeight)
            .background(hovering ? ink.opacity(0.05) : .clear, in: .capsule)
            .yyGlass(Capsule(), fill: glass, line: line, shadow: 0.06, radius: 7, liquid: false)
            .animation(YYMotion.quick, value: hovering)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(String(localized: "回到\(title)"))
    }
}

#endif
