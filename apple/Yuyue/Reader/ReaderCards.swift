import SwiftUI
import YuyueCore

/// Puts a card centred over `rect`, above it when there is room, below it when there is room
/// there, and otherwise clamped inside the viewport so it never clips past the window edges.
struct Above: ViewModifier {
    nonisolated enum Pointer: Equatable {
        /// Card sits above the anchor; pointer at its bottom edge points down.
        case bottom
        /// Card sits below the anchor; pointer at its top edge points up.
        case top
        /// Card overlaps the anchor because neither above nor below had room; no pointer.
        case none
    }

    nonisolated struct Placement: Equatable {
        let origin: CGPoint
        let pointer: Pointer
        let tipX: CGFloat
        let scaleAnchor: UnitPoint
    }

    let rect: CGRect
    let size: CGSize
    let insets: EdgeInsets
    @State private var card = CGSize(width: 332, height: 120)
    @State private var shown = false
    @AppStorage(LiquidGlass.key) private var liquidChosen = false
    @AppStorage(EInk.key) private var eink = false

    init(rect: CGRect, in size: CGSize, insets: EdgeInsets = .init()) {
        self.rect = rect
        self.size = size
        self.insets = insets
    }

    nonisolated static func place(rect: CGRect, card: CGSize, in size: CGSize, insets: EdgeInsets = .init()) -> Placement {
        let gap: CGFloat = 14
        let margin: CGFloat = 12
        let pointerClearance: CGFloat = 8

        let minX = insets.leading + margin
        let maxX = size.width - insets.trailing - card.width - margin
        let x: CGFloat
        if maxX >= minX {
            x = min(max(rect.midX - card.width / 2, minX), maxX)
        } else {
            let available = size.width - insets.leading - insets.trailing
            let centered = insets.leading + (available - card.width) / 2
            x = min(max(0, centered), max(0, size.width - card.width))
        }

        let minY = insets.top + margin
        let bottomEdge = size.height - insets.bottom - margin
        let maxY = bottomEdge - card.height

        let aboveY = rect.minY - card.height - gap
        let belowY = rect.maxY + gap

        let y: CGFloat
        let pointer: Pointer
        if maxY < minY {
            let available = size.height - insets.top - insets.bottom
            let centered = insets.top + (available - card.height) / 2
            y = min(max(0, centered), max(0, size.height - card.height))
            pointer = .none
        } else if aboveY >= minY && aboveY <= maxY {
            y = aboveY
            pointer = .bottom
        } else if belowY >= minY && belowY <= maxY {
            y = belowY
            pointer = .top
        } else if belowY < minY {
            y = minY
            pointer = .none
        } else if aboveY > maxY {
            y = maxY
            pointer = .none
        } else {
            // Neither side fits with the full gap (e.g. a full-column or cross-column selection):
            // pin inside the viewport on whichever side leaves more room outside the selection.
            let spaceAbove = max(0, rect.minY - minY)
            let spaceBelow = max(0, bottomEdge - rect.maxY)
            y = spaceAbove > spaceBelow ? minY : maxY
            if y + card.height + pointerClearance <= rect.minY {
                pointer = .bottom
            } else if y >= rect.maxY + pointerClearance {
                pointer = .top
            } else {
                pointer = .none
            }
        }

        // The little point at the words, kept off the rounded corners.
        let cornerInset = min(22, card.width / 2)
        let tipX = min(max(rect.midX - x, cornerInset), card.width - cornerInset)
        let anchorX = card.width > 0 ? min(max(tipX / card.width, 0), 1) : 0.5
        let anchorY: CGFloat = switch pointer {
        case .bottom: 1
        case .top: 0
        case .none: 0.5
        }
        return Placement(
            origin: CGPoint(x: x, y: y),
            pointer: pointer,
            tipX: tipX,
            scaleAnchor: UnitPoint(x: anchorX, y: anchorY)
        )
    }

    func body(content: Content) -> some View {
        let p = Self.place(rect: rect, card: card, in: size, insets: insets)
        content
            .background(alignment: p.pointer == .bottom ? .bottomLeading : .topLeading) {
                // Glass cards have no point; overlapping cards drop it too.
                if p.pointer != .none, !(liquidChosen && LiquidGlass.supported && !eink) {
                    let down = p.pointer == .bottom
                    RoundedRectangle(cornerRadius: 2).fill(YYColor.card)
                        .frame(width: 11, height: 11)
                        .rotationEffect(.degrees(45))
                        // Behind the card, so only the part sticking out shows its edge on white paper.
                        .shadow(color: .black.opacity(eink ? 0 : 0.12), radius: 2, y: down ? 1.5 : -1.5)
                        .offset(x: p.tipX - 5.5, y: down ? 5 : -5)
                }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { card = $0 }
            .scaleEffect(shown || YYMotion.reduce ? 1 : 0.92, anchor: p.scaleAnchor)
            .opacity(shown ? 1 : 0)
            .onAppear { withAnimation(YYMotion.standard) { shown = true } }
            .offset(x: p.origin.x, y: p.origin.y)
    }
}

// MARK: - The card over selected text

/// 选中文字: the four highlight colours (1–4) with the last one used ringed, the two lines, then
/// 想法 · 从这听 · 问 · 翻译 · 复制. Over a highlight already made, it changes its colour or
/// takes it off.
struct SelectionCard: View {
    let model: ReaderModel
    /// The highlight clicked, or nil for a fresh selection.
    let current: Mark?
    let thought: () -> Void
    var translate: (() -> Void)? = nil
    /// 问 and 分享, where the device has them.
    var ask: (() -> Void)?
    var share: (() -> Void)?
    @Environment(\.colorScheme) private var scheme
    private let tint = YYTint.standard
    #if os(iOS)
    private static let touch = true
    #else
    private static let touch = false
    #endif

    var body: some View {
        let hasNote = current?.note?.isEmpty == false
        VStack(spacing: 0) {
            if let note = current?.note, !note.isEmpty {
                #if os(macOS)
                MacSelectionNotePreview(note: note, accent: tint.accent, softBg: tint.accentSoft, onEdit: thought)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 2)
                #else
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Rectangle().fill(tint.accent).frame(width: 1.5)
                        Text(NoteRichText.attributed(note, size: 13, accent: tint.accent))
                            .font(.yy(size: 13))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .onTapGesture(perform: thought)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(action: thought) {
                        Image(systemName: "pencil")
                            .font(.yy(size: 12))
                            .foregroundStyle(tint.accent)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                Rectangle().fill(YYColor.line).frame(height: 0.5)
                #endif
            }
            HStack(alignment: .center, spacing: 0) {
                HStack(alignment: .top, spacing: Self.touch ? 10 : 12) {
                    ForEach(Array(MarkStyle.fillStyles.enumerated()), id: \.offset) { i, style in
                        Button { pick(style) } label: {
                            VStack(spacing: Self.touch ? 5 : 4) {
                                swatch(style)
                                #if os(macOS)
                                // The key that makes it, with the text still selected.
                                Text("\(i + 1)")
                                    .font(.yy(size: 10, weight: .semibold))
                                    .foregroundStyle(ringed(style) ? YYColor.t1 : YYColor.t2)
                                    .frame(width: 16, height: 14)
                                    .background(YYColor.inset, in: .rect(cornerRadius: 4))
                                #endif
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(YYPressStyle(scale: 0.94))
                        .help("\(style.name) · 按 \(i + 1)")
                        .accessibilityLabel(style.name)
                        .accessibilityAddTraits(ringed(style) ? .isSelected : [])
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: Self.touch ? 6 : 5) {
                    MarkStyleRail(
                        selected: current?.style ?? model.lastStyle,
                        touch: Self.touch,
                        onSelect: { pick($0) }
                    )
                    if let current {
                        Button { model.deleteMark(current) } label: {
                            Image(systemName: "trash")
                                .font(.yy(size: 12.5))
                                .foregroundStyle(YYColor.danger)
                                .frame(width: Self.touch ? 30 : 26, height: Self.touch ? 30 : 26)
                                .contentShape(.circle)
                        }
                        .accessibilityLabel(Text("删除划线"))
                        .buttonStyle(.plain)
                        .help("删除划线")
                    }
                }
            }
            .padding(.horizontal, Self.touch ? 12 : 16)
            .padding(.top, Self.touch ? 10 : 9)
            .padding(.bottom, Self.touch ? 8 : 7)
            Rectangle().fill(YYColor.line).frame(height: 0.5)
            HStack(spacing: 0) {
                action(hasNote ? String(localized: "改想法") : String(localized: "想法"), "square.and.pencil", thought, accent: hasNote)
                action(String(localized: "从这听"), "speaker.wave.2") {
                    if let current {
                        model.selection = TextSelection(section: current.section, start: .init(s: Int(current.start.sentence), o: 0), end: .init(s: Int(current.end.sentence), o: 0), text: current.text, rect: .zero)
                    }
                    model.readFromSelection()
                }
                if Self.touch, current == nil, model.contextLine != nil {
                    action(String(localized: "谁说的"), "person.crop.circle") { model.pickSpeakerFromMenu() }
                }
                if current == nil, let sel = model.selection, model.canPin {
                    action(String(localized: "对准"), "scope") { model.pinHere(section: sel.section, sentence: sel.start.s) }
                }
                if let ask { action(String(localized: "问"), "sparkle", ask, accent: true) }
                if let translate { action(String(localized: "翻译"), "translate", translate) }
                if let current, hasNote, let note = current.note {
                    Menu {
                        Button("复制想法") { model.copyText(note); model.dismissCards() }
                        Button("复制原文") { model.copyText(current.text); model.dismissCards() }
                        Divider()
                        Button("原文 + 想法") { model.copyQuoteAndNote(current); model.dismissCards() }
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "doc.on.doc").font(.yy(size: Self.touch ? 13.5 : 14.5)).frame(height: 16)
                            Text("复制")
                                .font(.yy(size: Self.touch ? 10.5 : 11))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(YYColor.t1)
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.touch ? 44 : 41)
                        .contentShape(.rect)
                    }
                    #if os(macOS)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    #endif
                    .frame(maxWidth: .infinity)
                } else {
                    action(String(localized: "复制"), "doc.on.doc") { model.copySelection() }
                }
                if let share { action(String(localized: "分享"), "square.and.arrow.up", share) }
            }
            .padding(.horizontal, Self.touch ? 4 : 6)
            .padding(.vertical, Self.touch ? 6 : 9)
        }
        .frame(width: Self.touch ? 340 : 332)
        .yyFloatCard(.rect(cornerRadius: YYRadius.block), shadow: scheme == .dark ? YYShadow.floatDark : YYShadow.floatLight)
    }

    private func ringed(_ style: MarkStyle) -> Bool {
        (current?.style ?? model.lastStyle) == style
    }

    private func swatch(_ style: MarkStyle) -> some View {
        Circle()
            .fill(style.swatchFill)
            .overlay(
                Circle().strokeBorder(
                    scheme == .dark ? Color.white.opacity(0.16) : Color(red: 51/255, green: 46/255, blue: 41/255, opacity: 0.10),
                    lineWidth: 0.75
                )
            )
            .frame(width: Self.touch ? 22 : 20, height: Self.touch ? 22 : 20)
            .padding(Self.touch ? 3 : 2.5)
            .overlay(Circle().strokeBorder(ringed(style) ? tint.accent : .clear, lineWidth: 1.5))
    }

    private func pick(_ style: MarkStyle) {
        if let current {
            model.setStyle(style, of: current)
            model.dismissCards()
        } else {
            model.mark(style)
        }
    }

    private func action(_ title: String, _ symbol: String, _ run: @escaping () -> Void, accent: Bool = false) -> some View {
        Button(action: run) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.yy(size: Self.touch ? 13.5 : 14.5)).frame(height: 16)
                Text(title)
                    .font(.yy(size: Self.touch ? 10.5 : 11, weight: accent ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(accent ? tint.accent : YYColor.t1)
            .frame(maxWidth: .infinity)
            .frame(height: Self.touch ? 44 : 41)
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
    }
}

#if os(macOS)
private struct MacSelectionNotePreview: View {
    let note: String
    let accent: Color
    let softBg: Color
    let onEdit: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: onEdit) {
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .top, spacing: 9) {
                    Capsule()
                        .fill(accent.opacity(hovered ? 0.85 : 0.55))
                        .frame(width: 2.5)
                        .padding(.vertical, 2)
                    Text(NoteRichText.attributed(note, size: 12, accent: accent))
                        .font(.yy(size: 12))
                        .lineSpacing(3.5)
                        .foregroundStyle(YYColor.t1.opacity(0.92))
                        .lineLimit(3)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)

                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(hovered ? accent : YYColor.t3.opacity(0.55))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(
                hovered ? softBg.opacity(0.65) : YYColor.bg,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(hovered ? accent.opacity(0.28) : YYColor.line, lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(YYPressStyle(scale: 0.985))
        .animation(YYMotion.quick, value: hovered)
        .onHover { hovered = $0 }
        .help(String(localized: "改想法"))
    }
}
#endif

/// Bespoke tall literary serif "A" with crisp vector line beneath it (wave, editorial double-rule
/// underline, or 4 spacious circular pearls) rendered in a 26×21 coordinate frame so every size
/// stays optically crisp across iOS and macOS.
struct MarkLineGlyph: View {
    let style: MarkStyle
    var selected: Bool = false
    var size: CGSize = CGSize(width: 24, height: 20)
    @Environment(\.colorScheme) private var scheme
    private let tint = YYTint.standard

    var body: some View {
        let letterColor: Color = if selected {
            scheme == .dark
                ? Color(yy: YYRGBA(242, 236, 224))
                : (style == .wave ? YYColor.t1 : tint.accent)
        } else {
            YYColor.t1.opacity(scheme == .dark ? 0.74 : 0.80)
        }
        let markColor: Color = if style == .wave {
            MarkStyle.waveInk
        } else {
            selected ? tint.accent : tint.accent.opacity(scheme == .dark ? 0.82 : 0.78)
        }

        Canvas { ctx, canvasSize in
            let s = min(canvasSize.width / 26.0, canvasSize.height / 21.0)
            let ox = (canvasSize.width - 26.0 * s) / 2.0
            let oy = (canvasSize.height - 21.0 * s) / 2.0
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }

            // Slender high-contrast literary serif A (even-odd counter cutout).
            var aPath = Path()
            aPath.move(to: pt(12.88, 1.55))
            aPath.addLine(to: pt(8.24, 13.45))
            aPath.addLine(to: pt(7.22, 13.56))
            aPath.addLine(to: pt(7.22, 14.10))
            aPath.addLine(to: pt(9.74, 14.10))
            aPath.addLine(to: pt(9.74, 13.56))
            aPath.addLine(to: pt(8.84, 13.45))
            aPath.addLine(to: pt(10.08, 10.22))
            aPath.addLine(to: pt(15.52, 10.22))
            aPath.addLine(to: pt(16.78, 13.45))
            aPath.addLine(to: pt(15.82, 13.56))
            aPath.addLine(to: pt(15.82, 14.10))
            aPath.addLine(to: pt(18.92, 14.10))
            aPath.addLine(to: pt(18.92, 13.56))
            aPath.addLine(to: pt(17.92, 13.45))
            aPath.addLine(to: pt(13.34, 1.55))
            aPath.closeSubpath()
            aPath.move(to: pt(12.74, 3.35))
            aPath.addLine(to: pt(15.16, 9.52))
            aPath.addLine(to: pt(10.36, 9.52))
            aPath.closeSubpath()
            ctx.fill(aPath, with: .color(letterColor), style: FillStyle(eoFill: true))

            switch style {
            case .wave:
                var wave = Path()
                wave.move(to: pt(3.2, 17.5))
                wave.addQuadCurve(to: pt(8.1, 17.5), control: pt(5.65, 15.6))
                wave.addQuadCurve(to: pt(13.0, 17.5), control: pt(10.55, 19.4))
                wave.addQuadCurve(to: pt(17.9, 17.5), control: pt(15.45, 15.6))
                wave.addQuadCurve(to: pt(22.8, 17.5), control: pt(20.35, 19.4))
                ctx.stroke(wave, with: .color(markColor), style: StrokeStyle(lineWidth: 1.45 * s, lineCap: .round, lineJoin: .round))
            case .underline:
                var primary = Path()
                primary.move(to: pt(3.4, 16.75))
                primary.addLine(to: pt(22.6, 16.75))
                ctx.stroke(primary, with: .color(markColor), style: StrokeStyle(lineWidth: 1.3 * s, lineCap: .round))
                var echo = Path()
                echo.move(to: pt(4.5, 19.15))
                echo.addLine(to: pt(21.5, 19.15))
                ctx.stroke(echo, with: .color(markColor.opacity(0.52)), style: StrokeStyle(lineWidth: 0.82 * s, lineCap: .round))
            case .dotted:
                let r = 1.28 * s
                for x: CGFloat in [4.6, 10.2, 15.8, 21.4] {
                    let c = pt(x, 17.5)
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(markColor))
                }
            default:
                break
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

/// Native Yuyue warm-stone capsule rail (`YYColor.inset`) with an elevated white/stone active pill
/// holding the three line-drawn styles (波浪线 · 下划线 · 点线), matching `单栏 | 双栏` and `全部 | 想法`.
struct MarkStyleRail: View {
    let selected: MarkStyle
    var touch: Bool = false
    var compact: Bool = false
    let onSelect: (MarkStyle) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let slotW: CGFloat = compact ? 28 : (touch ? 44 : 40)
        let slotH: CGFloat = compact ? 22 : (touch ? 32 : 30)
        let glyphSize = compact
            ? CGSize(width: 17, height: 14)
            : (touch ? CGSize(width: 24, height: 20) : CGSize(width: 23, height: 19))
        let activeFill = scheme == .dark ? Color(yy: YYRGBA(69, 67, 61)) : Color.white

        HStack(spacing: compact ? 1 : 2) {
            ForEach(MarkStyle.strokeStyles, id: \.self) { style in
                let on = selected == style
                Button {
                    withAnimation(YYMotion.quick) { onSelect(style) }
                } label: {
                    MarkLineGlyph(style: style, selected: on, size: glyphSize)
                        .frame(width: slotW, height: slotH)
                        .background {
                            if on {
                                Capsule()
                                    .fill(activeFill)
                                    .overlay(
                                        Capsule().strokeBorder(
                                            scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.05),
                                            lineWidth: 0.5
                                        )
                                    )
                                    .shadow(
                                        color: Color.black.opacity(scheme == .dark ? 0.36 : 0.09),
                                        radius: compact ? 2 : 3.5,
                                        y: compact ? 1 : 1.5
                                    )
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(YYPressStyle(scale: 0.95))
                #if os(macOS)
                .help(style == .wave ? "\(style.name) · 按 4" : style.name)
                #else
                .help(style.name)
                #endif
                .accessibilityLabel(style.name)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(compact ? 2 : 3)
        .background(YYColor.inset, in: .capsule)
        .overlay(Capsule().strokeBorder(YYColor.pillLine, lineWidth: 0.5))
    }
}

/// Renders user or AI-saved Markdown inside reading notes cleanly (bullets, numbered lists,
/// headings, blockquotes, bold next to CJK punctuation, italic, inline code, strikethrough)
/// while leaving plain-text thoughts completely untouched.
struct NoteRichText: View {
    let text: String
    var size: CGFloat = 12.8
    var clamped: Bool = false
    var color: Color = YYColor.t1.opacity(0.92)
    var accent: Color = YYTint.standard.accent

    private enum BlockKind {
        case spacer
        case heading(String)
        case bullet(String)
        case numbered(String, String)
        case quote(String)
        case paragraph(String)
    }

    var body: some View {
        if clamped {
            Text(Self.attributed(text, size: size, accent: accent))
                .font(.yy(size: size))
                .foregroundStyle(color)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            let parsed = Self.parseBlocks(text)
            if parsed.hasStructuredBlocks {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(parsed.blocks.enumerated()), id: \.offset) { idx, block in
                        switch block {
                        case .spacer:
                            Color.clear.frame(height: 2)
                        case .heading(let title):
                            Text(Self.inlineAttributed(title, size: size + 0.8, accent: accent))
                                .font(.yy(size: size + 0.8, weight: .semibold))
                                .foregroundStyle(YYColor.t1)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, idx > 0 ? 3 : 0)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        case .bullet(let content):
                            HStack(alignment: .top, spacing: 6) {
                                Text("•")
                                    .font(.yy(size: size, weight: .bold))
                                    .foregroundStyle(accent)
                                    .frame(width: 9, alignment: .center)
                                Text(Self.inlineAttributed(content, size: size, accent: accent))
                                    .font(.yy(size: size))
                                    .foregroundStyle(color)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        case .numbered(let marker, let content):
                            HStack(alignment: .top, spacing: 5) {
                                Text(marker)
                                    .font(.yy(size: max(11, size - 0.4), weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(accent)
                                Text(Self.inlineAttributed(content, size: size, accent: accent))
                                    .font(.yy(size: size))
                                    .foregroundStyle(color)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        case .quote(let content):
                            HStack(alignment: .top, spacing: 8) {
                                Capsule()
                                    .fill(accent.opacity(0.45))
                                    .frame(width: 2)
                                Text(Self.inlineAttributed(content, size: size, accent: accent))
                                    .font(.yy(size: size))
                                    .foregroundStyle(YYColor.t2)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        case .paragraph(let content):
                            Text(Self.inlineAttributed(content, size: size, accent: accent))
                                .font(.yy(size: size))
                                .foregroundStyle(color)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(Self.attributed(text, size: size, accent: accent))
                    .font(.yy(size: size))
                    .foregroundStyle(color)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private static func parseBlocks(_ raw: String) -> (blocks: [BlockKind], hasStructuredBlocks: Bool) {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        let lines = normalized.components(separatedBy: "\n")
        var out: [BlockKind] = []
        var structured = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if let last = out.last, case .spacer = last { continue }
                if !out.isEmpty { out.append(.spacer) }
                continue
            }
            if trimmed.firstMatch(of: /^([-*_])\1{2,}$/) != nil {
                structured = true
                continue
            }
            if let m = line.firstMatch(of: /^\s{0,3}#{1,6}\s+(.*)$/) {
                structured = true
                let title = String(m.1).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { out.append(.heading(title)) }
                continue
            }
            if let m = line.firstMatch(of: /^\s*[-*•]\s+(.*)$/) {
                structured = true
                out.append(.bullet(String(m.1)))
                continue
            }
            if let m = line.firstMatch(of: /^\s*(\d+[.、])\s+(.*)$/) {
                structured = true
                out.append(.numbered(String(m.1), String(m.2)))
                continue
            }
            if let m = line.firstMatch(of: /^\s*>\s?(.*)$/) {
                structured = true
                out.append(.quote(String(m.1)))
                continue
            }
            out.append(.paragraph(line))
        }
        while let last = out.last, case .spacer = last { out.removeLast() }
        return (out, structured)
    }

    static func inlineAttributed(_ text: String, size: CGFloat, accent: Color) -> AttributedString {
        renderSegments(BookCompanion.richSegments(from: text), size: size, accent: accent)
    }

    static func attributed(_ text: String, size: CGFloat, accent: Color) -> AttributedString {
        renderSegments(BookCompanion.richSegments(from: text), size: size, accent: accent)
    }

    private static func renderSegments(_ segments: [BookCompanion.RichSegment], size: CGFloat, accent: Color) -> AttributedString {
        var out = AttributedString()
        for seg in segments {
            switch seg {
            case .text(let s):
                out += AttributedString(s)
            case .bold(let s):
                var part = AttributedString(s)
                part.font = .yy(size: size, weight: .semibold)
                out += part
            case .italic(let s):
                var part = AttributedString(s)
                part.font = .yy(size: size).italic()
                out += part
            case .code(let s):
                var part = AttributedString(" \(s) ")
                part.font = .yy(size: max(10.5, size - 1), design: .monospaced)
                part.backgroundColor = YYColor.inset
                out += part
            case .strike(let s):
                var part = AttributedString(s)
                part.strikethroughStyle = .single
                part.foregroundColor = YYColor.t3
                out += part
            case .bullet:
                var dot = AttributedString("•\u{00A0}")
                dot.font = .yy(size: size, weight: .bold)
                dot.foregroundColor = accent
                out += dot
            case .quoteBar:
                var bar = AttributedString("▎\u{00A0}")
                bar.foregroundColor = YYColor.t3
                out += bar
            case .heading(let s):
                var part = AttributedString(s)
                part.font = .yy(size: size + 0.6, weight: .semibold)
                out += part
            case .citation(let n):
                out += AttributedString("[\(n)]")
            case .newline:
                out += AttributedString("\n")
            }
        }
        return out
    }
}

/// Dashed fold seam separating the excerpt and thought on desktop hand-journal cards & writing sheets.
struct DashedSeam: View {
    var color: Color = YYColor.t3.opacity(0.28)
    var body: some View {
        GeometryReader { g in
            Path { path in
                path.move(to: CGPoint(x: 0, y: 0.5))
                path.addLine(to: CGPoint(x: g.size.width, y: 0.5))
            }
            .stroke(color, style: StrokeStyle(lineWidth: 0.9, dash: [4, 4]))
        }
        .frame(height: 1)
    }
}

/// The words of a highlight drawn as in the book: a colour behind, or a crisp editorial line under
/// (warm vermilion sine wave, tinted double-rule underline, or spacious circular pearls).
struct MarkText: View {
    let mark: Mark
    var styleOverride: MarkStyle? = nil
    private let tint = YYTint.standard

    private var style: MarkStyle { styleOverride ?? mark.style }

    var body: some View {
        if !style.fills {
            if #available(macOS 15.0, iOS 18.0, *) {
                Text(mark.text)
                    .customAttribute(MarkLineAttribute())
                    .textRenderer(MarkLineRenderer(style: style, accent: tint.accent))
            } else {
                Text(fallbackAttributed)
            }
        } else {
            Text(fillAttributed)
        }
    }

    private var fillAttributed: AttributedString {
        var text = AttributedString(mark.text)
        text.backgroundColor = style.fill
        return text
    }

    private var fallbackAttributed: AttributedString {
        var text = AttributedString(mark.text)
        switch style {
        case .wave:
            text.underlineStyle = Text.LineStyle(pattern: .dot, color: MarkStyle.waveInk)
        case .underline:
            text.underlineStyle = Text.LineStyle(pattern: .solid, color: tint.accent)
        default:
            text.underlineStyle = Text.LineStyle(pattern: .dot, color: tint.accent.opacity(0.84))
        }
        return text
    }
}

@available(macOS 15.0, iOS 18.0, *)
struct MarkLineAttribute: TextAttribute {}

/// Draws crisp vector lines matching reader.css beneath every line of text marked `MarkLineAttribute`.
@available(macOS 15.0, iOS 18.0, *)
struct MarkLineRenderer: TextRenderer {
    let style: MarkStyle
    let accent: Color

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        for line in layout {
            ctx.draw(line)
            for run in line where run[MarkLineAttribute.self] != nil {
                let r = run.typographicBounds.rect
                switch style {
                case .wave:
                    var path = Path()
                    let y = r.maxY + 2.0
                    let halfWave: CGFloat = 6.5
                    let amp: CGFloat = 1.85
                    path.move(to: CGPoint(x: r.minX, y: y))
                    var x = r.minX
                    var up = true
                    while x < r.maxX {
                        let next = min(x + halfWave, r.maxX)
                        let frac = (next - x) / halfWave
                        path.addQuadCurve(
                            to: CGPoint(x: next, y: y),
                            control: CGPoint(x: (x + next) / 2, y: y + (up ? -amp : amp) * frac)
                        )
                        x = next
                        up.toggle()
                    }
                    ctx.stroke(path, with: .color(MarkStyle.waveInk), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                case .underline:
                    let y1 = r.maxY + 1.5
                    let y2 = y1 + 3.0
                    var primary = Path()
                    primary.move(to: CGPoint(x: r.minX, y: y1))
                    primary.addLine(to: CGPoint(x: r.maxX, y: y1))
                    ctx.stroke(primary, with: .color(accent.opacity(0.88)), style: StrokeStyle(lineWidth: 1.2))
                    var echo = Path()
                    echo.move(to: CGPoint(x: r.minX, y: y2))
                    echo.addLine(to: CGPoint(x: r.maxX, y: y2))
                    ctx.stroke(echo, with: .color(accent.opacity(0.40)), style: StrokeStyle(lineWidth: 0.72))
                case .dotted:
                    let y = r.maxY + 2.2
                    let pitch: CGFloat = 7.6
                    let radius: CGFloat = 1.05
                    let dotColor = accent.opacity(0.82)
                    var x = r.minX + pitch / 2
                    while x <= r.maxX - radius {
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                            with: .color(dotColor)
                        )
                        x += pitch
                    }
                default:
                    break
                }
            }
        }
    }
}

extension Int64 {
    /// "今天" · "10月3日"
    var dayText: String {
        let date = Date(timeIntervalSince1970: Double(self) / 1000)
        if Calendar.current.isDateInToday(date) { return String(localized: "今天") }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "昨天") }
        return date.formatted(.dateTime.month(.defaultDigits).day())
    }
}

#if os(iOS)
/// Liquid Glass when it's on (液态玻璃效果), frosted otherwise.
struct CapsuleGlass: ViewModifier {
    func body(content: Content) -> some View {
        content.yyGlass(Capsule(), fill: .clear, line: YYColor.line, shadow: 0.08, radius: 10, y: 4)
    }
}

/// 想法 on the phone. Supports expanding into Focus Mode for long thoughts.
struct PhoneThoughtSheet: View {
    @State private var confirming: YYConfirm?
    let mark: Mark
    var subtitle: String = ""
    var initialFocus: Bool = false
    var onCopy: ((String) -> Void)? = nil
    var onStyleChange: ((MarkStyle) -> Void)? = nil
    let save: (String?) -> Void
    let cancel: () -> Void
    @State private var text = ""
    @State private var focusMode = false
    @State private var quoteCollapsed = false
    @State private var activeStyle: MarkStyle = .yellow
    @State private var copiedNote = false
    @State private var copiedQuote = false
    @State private var detent: PresentationDetent = .medium
    @FocusState private var focused: Bool
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.all.first { $0.id == tintID } ?? .byDefault }

    private var isDirty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            != (mark.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: YYUI.s(8)) {
                HStack(spacing: YYUI.s(7)) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(styleDot(activeStyle))
                            .frame(width: 7, height: 7)
                        Text(subtitle.isEmpty ? String(localized: "想法") : subtitle)
                            .font(YYUI.font(11, .medium))
                            .foregroundStyle(tint.accent)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(tint.accentSoft, in: .capsule)

                    Text(focusMode ? String(localized: "专注写作室") : (mark.note == nil ? String(localized: "写想法") : String(localized: "改想法")))
                        .font(YYUI.font(14, .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)

                    if isDirty {
                        Text("· 未保存")
                            .font(YYUI.font(11))
                            .foregroundStyle(tint.accent)
                    }
                }
                Spacer(minLength: YYUI.s(6))
                HStack(spacing: YYUI.s(8)) {
                    Button {
                        withAnimation(YYMotion.quick) {
                            focusMode.toggle()
                            detent = focusMode ? .large : .medium
                            if !focusMode {
                                quoteCollapsed = false
                            }
                        }
                    } label: {
                        Image(systemName: focusMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(YYUI.font(10.5, .semibold))
                            .foregroundStyle(focusMode ? tint.accent : YYColor.t2)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: YYUI.s(28), height: YYUI.s(28))
                            .background(focusMode ? tint.accentSoft : YYColor.inset, in: .circle)
                            .overlay {
                                if focusMode {
                                    Circle().strokeBorder(tint.edge, lineWidth: 0.75)
                                }
                            }
                            .contentShape(Circle().inset(by: -6))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.94))
                    .accessibilityLabel(focusMode ? String(localized: "退出专注") : String(localized: "专注写作"))

                    Button(action: requestCancel) {
                        Image(systemName: "xmark")
                            .font(YYUI.font(10, .bold))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: YYUI.s(28), height: YYUI.s(28))
                            .background(YYColor.inset, in: .circle)
                            .contentShape(Circle().inset(by: -6))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.94))
                    .accessibilityLabel("关上")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, YYUI.s(20))
            .padding(.top, YYUI.sheetGrabberTop)
            .padding(.bottom, YYUI.s(12))

            // Upper Quote Zone
            VStack(alignment: .leading, spacing: YYUI.s(6)) {
                MarkText(mark: mark, styleOverride: activeStyle)
                    .font(YYUI.font(focusMode ? 13.5 : 13, design: .serif))
                    .lineSpacing(YYUI.s(4))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(quoteCollapsed ? 1 : (focusMode ? 5 : 3))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack(spacing: YYUI.s(12)) {
                    Button(copiedQuote ? String(localized: "✓ 已复制原文") : String(localized: "复制原文")) {
                        copy(mark.text)
                        flashCopyQuote()
                    }
                    .font(YYUI.font(11.5))
                    .foregroundStyle(copiedQuote ? YYColor.ok : YYColor.t3)
                    .buttonStyle(.plain)
                    if mark.text.count > 48 {
                        Button(quoteCollapsed ? String(localized: "展开原文") : String(localized: "收起原文")) {
                            withAnimation(YYMotion.quick) { quoteCollapsed.toggle() }
                        }
                        .font(YYUI.font(11.5))
                        .foregroundStyle(YYColor.t3)
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, YYUI.s(20))
            .padding(.bottom, YYUI.s(12))

            // Dashed Paper Fold Seam
            DashedSeam()
                .padding(.horizontal, YYUI.s(20))

            // Lower Borderless Paper Writing Zone
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("在纸面上自由写下你的想法，支持分段与修改…")
                        .font(YYUI.font(focusMode ? 15.5 : 14.5))
                        .foregroundStyle(YYColor.t3.opacity(0.8))
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $text)
                    .font(YYUI.font(focusMode ? 15.5 : 14.5))
                    .focused($focused)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: focusMode ? 190 : 128, maxHeight: .infinity)
            }
            .padding(.horizontal, YYUI.s(16))
            .padding(.top, YYUI.s(10))
            .padding(.bottom, YYUI.s(8))
            .background(focusMode ? Color.clear : YYColor.bg.opacity(0.65))

            // Tools & Style Strip
            VStack(spacing: YYUI.s(8)) {
                if onStyleChange != nil {
                    HStack(spacing: YYUI.s(8)) {
                        HStack(spacing: YYUI.s(6)) {
                            ForEach(MarkStyle.fillStyles, id: \.self) { style in
                                let selected = activeStyle == style
                                Button {
                                    activeStyle = style
                                    onStyleChange?(style)
                                } label: {
                                    Circle()
                                        .fill(style.swatchFill)
                                        .frame(width: 18, height: 18)
                                        .padding(2.5)
                                        .overlay(Circle().strokeBorder(selected ? tint.accent : .clear, lineWidth: 1.5))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(style.name)
                            }
                        }
                        MarkStyleRail(selected: activeStyle, touch: true, compact: true) { style in
                            activeStyle = style
                            onStyleChange?(style)
                        }
                        Spacer(minLength: 0)
                        Text(String(localized: "\(text.count) 字"))
                            .font(YYUI.font(11.5).monospacedDigit())
                            .foregroundStyle(YYColor.t3)
                    }
                }
                HStack(spacing: YYUI.s(12)) {
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            copy(text.trimmingCharacters(in: .whitespacesAndNewlines))
                            flashCopyNote()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: copiedNote ? "checkmark" : "doc.on.doc")
                                    .font(YYUI.font(10.5, .medium))
                                Text(copiedNote ? String(localized: "已复制") : String(localized: "复制"))
                                    .font(YYUI.font(12))
                            }
                            .foregroundStyle(copiedNote ? YYColor.ok : YYColor.t2)
                        }
                        .buttonStyle(.plain)
                    }
                    if mark.note != nil {
                        Button("删掉想法", role: .destructive) { confirming = YYConfirm(title: String(localized: "删掉这条想法？"), message: String(localized: "划线还在，只删写下的想法。"), button: String(localized: "删掉")) { save(nil) } }
                            .font(YYUI.font(12, .medium))
                            .foregroundStyle(YYColor.danger)
                            .buttonStyle(.plain)
                    }
                    if onStyleChange == nil {
                        Text(String(localized: "\(text.count) 字"))
                            .font(YYUI.font(11.5).monospacedDigit())
                            .foregroundStyle(YYColor.t3)
                    }
                    Spacer(minLength: 0)
                    Button("取消", action: requestCancel)
                        .buttonStyle(YYButtonStyle(kind: .ghost))
                    Button("保存") { save(text) }
                        .buttonStyle(YYButtonStyle(kind: .main))
                }
            }
            .padding(.horizontal, YYUI.s(20))
            .padding(.top, YYUI.s(10))
            .padding(.bottom, YYUI.s(14))
            .overlay(alignment: .top) { Rectangle().fill(YYColor.line).frame(height: 0.5) }
            .background(YYColor.card)
        }
        .background(focusMode ? YYColor.bg : YYColor.card)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationBackground(focusMode ? YYColor.bg : YYColor.card)
        .presentationDragIndicator(.visible)
        .onAppear {
            text = mark.note ?? ""
            activeStyle = mark.style
            focusMode = initialFocus
            detent = (initialFocus || (mark.note?.count ?? 0) > 120) ? .large : .medium
            focused = true
        }
        .onChange(of: detent) { _, newDetent in
            if newDetent == .medium, focusMode {
                withAnimation(YYMotion.quick) {
                    focusMode = false
                    quoteCollapsed = false
                }
            }
        }
        .yyConfirm($confirming)
    }

    private func styleDot(_ style: MarkStyle) -> Color {
        switch style {
        case .yellow: Color(red: 0.85, green: 0.65, blue: 0.21)
        case .blue: Color(red: 0.31, green: 0.56, blue: 0.76)
        case .pink: Color(red: 0.83, green: 0.42, blue: 0.43)
        case .wave: YYColor.hlR
        case .underline, .dotted: tint.accent
        }
    }

    private func flashCopyNote() {
        withAnimation(YYMotion.quick) { copiedNote = true }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(YYMotion.quick) { copiedNote = false }
        }
    }

    private func flashCopyQuote() {
        withAnimation(YYMotion.quick) { copiedQuote = true }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(YYMotion.quick) { copiedQuote = false }
        }
    }

    private func requestCancel() {
        if isDirty {
            confirming = YYConfirm(
                title: String(localized: "放弃未保存的改动？"),
                message: String(localized: "你刚才修改了想法内容，现在关闭不会保存。"),
                button: String(localized: "不保存")
            ) { cancel() }
        } else {
            cancel()
        }
    }

    private func copy(_ value: String) {
        if let onCopy {
            onCopy(value)
        } else {
            UIPasteboard.general.string = value
        }
    }
}
#endif
