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
            .animation(shown && !YYMotion.reduce ? .spring(duration: 0.28, bounce: 0.08) : nil, value: card)
    }
}

// MARK: - The card over selected text

/// Shared host contract so E-book (`ReaderModel`), Audiobook, and Podcast (`MediaReaderController`)
/// all render the exact same `SelectionCard` with zero UI duplication.
@MainActor
protocol SelectionCardHost: AnyObject {
    var core: YuyueCore { get }
    var selection: TextSelection? { get set }
    var lastStyle: MarkStyle { get }
    var overlappingSelectionMark: Mark? { get }
    var hasSpeakerContext: Bool { get }
    var canPin: Bool { get }
    @discardableResult func mark(_ style: MarkStyle?, note: String?) -> Mark?
    func setStyle(_ style: MarkStyle, of mark: Mark)
    func deleteMark(_ mark: Mark)
    func dismissCards()
    func copySelection()
    func copyText(_ text: String)
    func copyQuoteAndNote(_ mark: Mark)
    func readFromSelection()
    func pickSpeakerFromMenu()
    func pinHere(section: UInt32, sentence: Int)
}

extension ReaderModel: SelectionCardHost {
    var hasSpeakerContext: Bool { contextLine != nil }
}

/// 选中文字: the highlight colours (1–3) with the last one used ringed, the line styles, then
/// a compact 5-action primary row + spring-expanding `⌄` drawer for secondary actions (including
/// 着色 / 复制 / 分享 / 谁说的 / 对准). Over a highlight already made, it changes its colour or
/// takes it off.
struct SelectionCard: View {
    let model: any SelectionCardHost
    /// The highlight clicked, or nil for a fresh selection.
    let current: Mark?
    let thought: () -> Void
    var shadow: (() -> Void)? = nil
    var translate: (() -> Void)? = nil
    /// Quick dictionary lookup bar shown at the top when a tap inside an existing highlight hit a foreign word.
    var lookupWord: (text: String, run: () -> Void)? = nil
    /// Dictionary lookup action for a selected word/phrase or highlight.
    var lookUp: (() -> Void)? = nil
    /// 问, 着色, 分享 and 自定义搜索引擎查词, where the surface supports them.
    var ask: (() -> Void)?
    var colorRule: (() -> Void)? = nil
    var share: (() -> Void)?
    var webSearch: ((WebSearchEngine, String) -> Void)? = nil
    @Environment(\.colorScheme) private var scheme
    @AppStorage(WebSearchPrefs.placementKey) private var webSearchPlacementRaw = WebSearchPrefs.Placement.off.rawValue
    @State private var expanded = false
    private let tint = YYTint.standard
    #if os(iOS)
    private static let touch = true
    #else
    private static let touch = false
    #endif

    private enum ActionItem: Identifiable {
        case standard(id: String, title: String, symbol: String, accent: Bool, run: () -> Void)
        case copyMenu(current: Mark, note: String)

        var id: String {
            switch self {
            case .standard(let id, _, _, _, _): id
            case .copyMenu: "copy-menu"
            }
        }
    }

    private static var drawerSpring: Animation? {
        YYMotion.reduce ? nil : .spring(duration: 0.28, bounce: 0.08)
    }

    private func buildActions(hasNote: Bool) -> [ActionItem] {
        var items: [ActionItem] = [
            .standard(
                id: "thought",
                title: hasNote ? String(localized: "编辑想法") : String(localized: "想法"),
                symbol: "square.and.pencil",
                accent: false,
                run: thought
            ),
            .standard(
                id: "listen",
                title: String(localized: "从此处朗读"),
                symbol: "speaker.wave.2",
                accent: false,
                run: {
                    if let current {
                        model.selection = TextSelection(
                            section: current.section,
                            start: .init(s: Int(current.start.sentence), o: 0),
                            end: .init(s: Int(current.end.sentence), o: 0),
                            text: current.text,
                            rect: .zero
                        )
                    }
                    model.readFromSelection()
                }
            ),
        ]
        if let ask {
            items.append(.standard(id: "ask", title: String(localized: "问"), symbol: "sparkle", accent: false, run: ask))
        }
        if let translate {
            items.append(.standard(id: "translate", title: String(localized: "翻译"), symbol: "translate", accent: false, run: translate))
        }
        if let current, hasNote, let note = current.note {
            items.append(.copyMenu(current: current, note: note))
        } else {
            items.append(.standard(id: "copy", title: String(localized: "复制"), symbol: "doc.on.doc", accent: false, run: { model.copySelection() }))
        }
        if let lookUp {
            items.append(.standard(id: "lookup", title: String(localized: "查词典"), symbol: "character.book.closed", accent: false, run: lookUp))
        }
        if current == nil, let colorRule {
            items.append(.standard(id: "color", title: String(localized: "着色"), symbol: "drop.halffull", accent: false, run: colorRule))
        }
        if let share {
            items.append(.standard(id: "share", title: String(localized: "分享"), symbol: "square.and.arrow.up", accent: false, run: share))
        }
        if let shadow {
            items.append(.standard(id: "shadow", title: String(localized: "跟读"), symbol: "waveform.and.mic", accent: false, run: shadow))
        }
        if Self.touch, current == nil, model.hasSpeakerContext {
            items.append(.standard(id: "who", title: String(localized: "说话人"), symbol: "person.crop.circle", accent: false, run: { model.pickSpeakerFromMenu() }))
        }
        if current == nil, let sel = model.selection, model.canPin {
            items.append(.standard(id: "pin", title: String(localized: "对准"), symbol: "scope", accent: false, run: { model.pinHere(section: sel.section, sentence: sel.start.s) }))
        }
        return items
    }

    var body: some View {
        let hasNote = current?.note?.isEmpty == false
        let allActions = buildActions(hasNote: hasNote)
        let selectedQuery = (current?.text ?? model.selection?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let webPlacement = WebSearchPrefs.Placement(rawValue: webSearchPlacementRaw) ?? .off
        let hasWebSearch = webSearch != nil && !selectedQuery.isEmpty && webPlacement != .off
        let showsExpand = allActions.count > 5 || (hasWebSearch && webPlacement == .drawer)
        let primaryActions = allActions.count > 5 ? Array(allActions.prefix(5)) : allActions
        let extraActions = allActions.count > 5 ? Array(allActions.dropFirst(5)) : []
        let actionColCount = max(1, primaryActions.count)
        let actionHPad: CGFloat = Self.touch ? 5 : 6
        let expandGutter: CGFloat = showsExpand ? (Self.touch ? 36 : 32) : 0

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
                            .foregroundStyle(YYColor.t2)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                Rectangle().fill(YYColor.line).frame(height: 0.5)
                #endif
            }
            if let lw = lookupWord {
                Button(action: lw.run) {
                    HStack(spacing: 7) {
                        Image(systemName: "character.book.closed")
                            .font(.yy(size: Self.touch ? 13 : 12, weight: .medium))
                            .foregroundStyle(tint.accent)
                        Text("查词典")
                            .font(.yy(size: Self.touch ? 12 : 11.5))
                            .foregroundStyle(YYColor.t2)
                        Text(lw.text)
                            .font(.yy(size: Self.touch ? 13 : 12.5, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(YYColor.t3)
                    }
                    .padding(.horizontal, Self.touch ? 12 : 14)
                    .frame(height: Self.touch ? 40 : 34)
                    .contentShape(.rect)
                }
                .buttonStyle(YYPressStyle(scale: 0.985))
                .accessibilityLabel(Text("查词典 \(lw.text)"))
                Rectangle().fill(YYColor.line).frame(height: 0.5)
            }
            let overlapping = current == nil && model.selection != nil ? model.overlappingSelectionMark : nil
            let deleteTarget = current ?? overlapping
            HStack(alignment: .center, spacing: 0) {
                HStack(alignment: .top, spacing: Self.touch ? (deleteTarget != nil ? 7 : 10) : 12) {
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
                        .help(current?.style == style ? "\(style.name) · \(String(localized: "删除划线"))" : "\(style.name) · 按 \(i + 1)")
                        .accessibilityLabel(style.name)
                        .accessibilityAddTraits(ringed(style) ? .isSelected : [])
                    }
                }
                Spacer(minLength: 6)
                HStack(spacing: Self.touch ? 6 : 6) {
                    MarkStyleRail(
                        selected: current?.style ?? model.lastStyle,
                        touch: Self.touch,
                        onSelect: { pick($0) }
                    )
                    if let deleteTarget {
                        Button { model.deleteMark(deleteTarget) } label: {
                            HStack(spacing: 3.5) {
                                Image(systemName: "trash")
                                    .font(.yy(size: Self.touch ? 11.5 : 11, weight: .medium))
                                Text("清除")
                                    .font(.yy(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(YYColor.danger)
                            .padding(.horizontal, Self.touch ? 9 : 8)
                            .frame(height: Self.touch ? 32 : 28)
                            .background(YYColor.danger.opacity(scheme == .dark ? 0.18 : 0.10), in: .capsule)
                            .contentShape(.capsule)
                        }
                        .accessibilityLabel(Text("删除划线"))
                        .buttonStyle(YYPressStyle(scale: 0.94))
                        .help(String(localized: "删除划线"))
                    }
                }
            }
            .padding(.horizontal, Self.touch ? 12 : 16)
            .padding(.top, Self.touch ? 10 : 9)
            .padding(.bottom, Self.touch ? 8 : 7)
            Rectangle().fill(YYColor.line).frame(height: 0.5)
            HStack(spacing: 0) {
                ForEach(primaryActions) { item in
                    actionView(item)
                }
                if showsExpand {
                    Button {
                        withAnimation(Self.drawerSpring) {
                            expanded.toggle()
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(expanded ? YYColor.t1 : YYColor.t2)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                            .frame(width: 24, height: 24)
                            .background(YYColor.inset, in: .circle)
                            .frame(width: Self.touch ? 36 : 32, height: Self.touch ? 44 : 41)
                            .contentShape(.rect)
                    }
                    .buttonStyle(YYPressStyle(scale: 0.92))
                    .accessibilityLabel(expanded ? Text("收起") : Text("更多操作"))
                    .help(expanded ? String(localized: "收起") : String(localized: "更多操作"))
                }
            }
            .padding(.horizontal, actionHPad)
            .padding(.vertical, Self.touch ? 5 : 7)

            if showsExpand, expanded, (!extraActions.isEmpty || (hasWebSearch && webPlacement == .drawer)) {
                VStack(spacing: 0) {
                    if !extraActions.isEmpty {
                        Rectangle().fill(YYColor.line).frame(height: 0.5)
                        let rows = stride(from: 0, to: extraActions.count, by: actionColCount).map {
                            Array(extraActions[$0 ..< min($0 + actionColCount, extraActions.count)])
                        }
                        VStack(spacing: 2) {
                            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                                HStack(spacing: 0) {
                                    ForEach(0 ..< actionColCount, id: \.self) { idx in
                                        if idx < row.count {
                                            actionView(row[idx])
                                        } else {
                                            Color.clear
                                                .frame(maxWidth: .infinity)
                                                .frame(height: 1)
                                        }
                                    }
                                    if expandGutter > 0 {
                                        Color.clear.frame(width: expandGutter, height: 1)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, actionHPad)
                        .padding(.vertical, Self.touch ? 5 : 6)
                    }
                    if hasWebSearch, webPlacement == .drawer, let webSearch {
                        WebSearchOrbsStrip(
                            core: model.core,
                            query: selectedQuery,
                            touch: Self.touch,
                            columns: actionColCount,
                            horizontalPadding: actionHPad,
                            trailingGutter: expandGutter
                        ) { engine in
                            webSearch(engine, selectedQuery)
                        }
                    }
                }
                .transition(YYMotion.reduce ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
            if hasWebSearch, webPlacement == .rail, let webSearch {
                WebSearchOrbsStrip(
                    core: model.core,
                    query: selectedQuery,
                    touch: Self.touch,
                    columns: actionColCount,
                    horizontalPadding: actionHPad,
                    trailingGutter: expandGutter
                ) { engine in
                    webSearch(engine, selectedQuery)
                }
            }
        }
        .frame(width: Self.touch ? 340 : 332)
        .clipped()
        .yyFloatCard(.rect(cornerRadius: YYRadius.block), shadow: scheme == .dark ? YYShadow.floatDark : YYShadow.floatLight)
        .onChange(of: current?.id) { expanded = false }
        .onChange(of: model.selection?.text) { expanded = false }
    }

    @ViewBuilder
    private func actionView(_ item: ActionItem) -> some View {
        switch item {
        case .standard(_, let title, let symbol, let accent, let run):
            action(title, symbol, run, accent: accent)
        case .copyMenu(let current, let note):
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
        }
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
            if current.style == style {
                model.deleteMark(current)
            } else {
                model.setStyle(style, of: current)
                model.dismissCards()
            }
        } else {
            _ = model.mark(style, note: nil)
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
        .help(String(localized: "编辑想法"))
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

/// Full CommonMark + GFM + reading-note Markdown AST parser (headings H1–H6 & Setext, paragraphs with soft breaks,
/// nested unordered/ordered/task lists, nested blockquotes & callouts, fenced code blocks, GFM pipe tables with
/// alignment, horizontal rules, footnotes, and recursive CJK-safe inline formatting including bold, italic,
/// bold-italic, strikethrough, `==highlight==`, inline code, links, autolinks, images, escapes, and lightweight HTML).
nonisolated enum NoteMarkdown {
    enum ListKind: Equatable, Sendable {
        case unordered
        case ordered
        case task
    }

    enum TableAlign: Equatable, Sendable {
        case left
        case center
        case right
    }

    indirect enum Inline: Equatable, Sendable {
        case text(String)
        case strong([Inline])
        case emphasis([Inline])
        case strike([Inline])
        case highlight([Inline])
        case underline([Inline])
        case codeSpan(String)
        case link([Inline], String)
        case image(String, String)
        case footnoteRef(String)
        case superText(String)
        case subText(String)
        case softBreak
    }

    indirect enum Block: Equatable, Sendable {
        case heading(level: Int, inlines: [Inline])
        case paragraph([Inline])
        case listItem(kind: ListKind, indent: Int, marker: String, checked: Bool?, inlines: [Inline])
        case blockQuote(children: [Block], calloutType: String?, calloutTitle: String?)
        case codeBlock(language: String?, code: String)
        case table(alignments: [TableAlign], headers: [[Inline]], rows: [[[Inline]]])
        case horizontalRule
        case footnoteDef(label: String, inlines: [Inline])
    }

    static func normalizeNewlines(_ raw: String) -> String {
        guard raw.contains("\r") else { return raw }
        return raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    static func safeLinkURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" || scheme == "mailto"
        else { return nil }
        return url
    }

    static func parse(_ rawText: String) -> [Block] {
        let normalized = normalizeNewlines(rawText)
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let lines = normalized.components(separatedBy: "\n")
        return parseLines(lines, depth: 0)
    }

    static func parseInlines(_ text: String) -> [Inline] {
        guard !text.isEmpty else { return [] }
        var out: [Inline] = []
        parseInlineCore(Array(text), start: 0, end: text.count, into: &out, depth: 0)
        return out
    }

    private static func parseLines(_ lines: [String], depth: Int) -> [Block] {
        var blocks: [Block] = []
        var i = 0
        let end = lines.count

        while i < end {
            let line = lines[i]
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                i += 1
                continue
            }

            // 1. Fenced code block (``` or ~~~)
            if let fm = line.firstMatch(of: /^[ ]{0,3}(`{3,}|~{3,})[ \t]*([^\s`~]*).*$/) {
                let fence = String(fm.1)
                let fenceChar = fence.first!
                let fenceLen = fence.count
                let rawLang = String(fm.2).trimmingCharacters(in: .whitespaces)
                let lang = rawLang.isEmpty ? nil : rawLang
                var codeLines: [String] = []
                i += 1
                while i < end {
                    let cur = lines[i]
                    let trimmedEnd = cur.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
                    let trimmedStart = trimmedEnd.drop(while: { $0 == " " })
                    let leadingSpaces = trimmedEnd.count - trimmedStart.count
                    if leadingSpaces <= 3, trimmedStart.count >= fenceLen, trimmedStart.allSatisfy({ $0 == fenceChar }) {
                        i += 1
                        break
                    }
                    codeLines.append(cur)
                    i += 1
                }
                blocks.append(.codeBlock(language: lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            // 2. ATX Heading (# ... ######)
            if let hm = line.firstMatch(of: /^[ ]{0,3}(#{1,6})[ \t]+(.*?)(?:[ \t]+#+)?[ \t]*$/) {
                let level = hm.1.count
                let content = String(hm.2).trimmingCharacters(in: .whitespaces)
                if !content.isEmpty {
                    blocks.append(.heading(level: level, inlines: parseInlines(content)))
                }
                i += 1
                continue
            }

            // 3. Blockquote (> ...) with nested blocks & optional [!callout]
            if line.firstMatch(of: /^[ ]{0,3}>[ ]?(.*)$/) != nil {
                var quoteLines: [String] = []
                while i < end, let qm = lines[i].firstMatch(of: /^[ ]{0,3}>[ ]?(.*)$/) {
                    quoteLines.append(String(qm.1))
                    i += 1
                }
                var calloutType: String?
                var calloutTitle: String?
                var bodyStart = 0
                if let first = quoteLines.first?.trimmingCharacters(in: .whitespaces),
                   let cm = first.firstMatch(of: /^\[!([A-Za-z]+)\][ \t]*(.*)$/) {
                    calloutType = String(cm.1).uppercased()
                    let title = String(cm.2).trimmingCharacters(in: .whitespaces)
                    calloutTitle = title.isEmpty ? nil : title
                    bodyStart = 1
                }
                let innerLines = Array(quoteLines.dropFirst(bodyStart))
                let innerBlocks: [Block]
                if depth < 4, !innerLines.isEmpty {
                    innerBlocks = parseLines(innerLines, depth: depth + 1)
                } else {
                    innerBlocks = innerLines
                        .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                        .map { .paragraph(parseInlines($0)) }
                }
                blocks.append(.blockQuote(children: innerBlocks, calloutType: calloutType, calloutTitle: calloutTitle))
                continue
            }

            // 4. GFM Pipe Table
            if i + 1 < end, let aligns = parseTableDelimiter(lines[i + 1]) {
                let headerCells = splitTableRow(line)
                if !headerCells.isEmpty && (line.contains("|") || headerCells.count == aligns.count) {
                    let colCount = max(aligns.count, headerCells.count)
                    let normAligns = (0 ..< colCount).map { $0 < aligns.count ? aligns[$0] : TableAlign.left }
                    let headers = (0 ..< colCount).map { parseInlines($0 < headerCells.count ? headerCells[$0] : "") }
                    var rows: [[[Inline]]] = []
                    i += 2
                    while i < end,
                          !lines[i].trimmingCharacters(in: .whitespaces).isEmpty,
                          lines[i].contains("|"),
                          !isBlockOpener(lines[i]) {
                        let cells = splitTableRow(lines[i])
                        rows.append((0 ..< colCount).map { parseInlines($0 < cells.count ? cells[$0] : "") })
                        i += 1
                    }
                    blocks.append(.table(alignments: normAligns, headers: headers, rows: rows))
                    continue
                }
            }

            // 5. Horizontal Rule
            if isHorizontalRule(line) {
                blocks.append(.horizontalRule)
                i += 1
                continue
            }

            // 6. Footnote definition ([^1]: ...)
            if let fnm = line.firstMatch(of: /^[ ]{0,3}\[\^([^\]]+)\]:[ \t]*(.*)$/) {
                let label = String(fnm.1).trimmingCharacters(in: .whitespaces)
                var bodyLines = [String(fnm.2).trimmingCharacters(in: .whitespaces)]
                i += 1
                while i < end,
                      !lines[i].trimmingCharacters(in: .whitespaces).isEmpty,
                      (lines[i].hasPrefix("  ") || lines[i].hasPrefix("\t")),
                      !isBlockOpener(lines[i]) {
                    bodyLines.append(lines[i].trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                blocks.append(.footnoteDef(label: label, inlines: parseParagraphLines(bodyLines)))
                continue
            }

            // 7. Task / Unordered / Ordered List Item
            if let li = matchListItem(line) {
                var itemLines = [li.body]
                i += 1
                while i < end,
                      !lines[i].trimmingCharacters(in: .whitespaces).isEmpty,
                      (lines[i].hasPrefix("  ") || lines[i].hasPrefix("\t")),
                      !isBlockOpener(lines[i]) {
                    itemLines.append(lines[i].trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                blocks.append(.listItem(
                    kind: li.kind,
                    indent: li.indent,
                    marker: li.marker,
                    checked: li.checked,
                    inlines: parseParagraphLines(itemLines)
                ))
                continue
            }

            // 8. Setext Heading
            if i + 1 < end, let level = setextLevel(lines[i + 1]) {
                blocks.append(.heading(level: level, inlines: parseInlines(line.trimmingCharacters(in: .whitespaces))))
                i += 2
                continue
            }

            // 9. Paragraph
            var paraLines = [line]
            i += 1
            while i < end, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty, !isBlockOpener(lines[i]) {
                if i + 1 < end, (parseTableDelimiter(lines[i + 1]) != nil || setextLevel(lines[i + 1]) != nil) {
                    break
                }
                paraLines.append(lines[i])
                i += 1
            }
            blocks.append(.paragraph(parseParagraphLines(paraLines)))
        }

        return blocks
    }

    private static func isHorizontalRule(_ line: String) -> Bool {
        line.firstMatch(of: /^[ ]{0,3}(?:(\*[ \t]*){3,}|(-[ \t]*){3,}|(_[ \t]*){3,})$/) != nil
    }

    private static func setextLevel(_ line: String) -> Int? {
        if line.firstMatch(of: /^[ ]{0,3}={2,}[ \t]*$/) != nil { return 1 }
        if line.firstMatch(of: /^[ ]{0,3}-{2,}[ \t]*$/) != nil { return 2 }
        return nil
    }

    private static func isBlockOpener(_ line: String) -> Bool {
        line.firstMatch(of: /^[ ]{0,3}(`{3,}|~{3,})/) != nil
            || line.firstMatch(of: /^[ ]{0,3}(#{1,6})[ \t]+/) != nil
            || line.firstMatch(of: /^[ ]{0,3}>/) != nil
            || isHorizontalRule(line)
            || line.firstMatch(of: /^[ ]{0,3}\[\^[^\]]+\]:[ \t]*/) != nil
            || matchListItem(line) != nil
    }

    private static func computeIndent(_ ws: Substring) -> Int {
        var cols = 0
        for c in ws { cols += (c == "\t" ? 2 : 1) }
        return min(5, max(0, cols / 2))
    }

    private static func matchListItem(_ line: String) -> (kind: ListKind, indent: Int, marker: String, checked: Bool?, body: String)? {
        if let m = line.firstMatch(of: /^([ \t]*)[-*+•][ \t]+\[([ xX])\][ \t]+(.*)$/) {
            let done = m.2 == "x" || m.2 == "X"
            return (.task, computeIndent(m.1), done ? "☑" : "☐", done, String(m.3))
        }
        if let m = line.firstMatch(of: /^([ \t]*)[-*+•][ \t]+(.*)$/) {
            let indent = computeIndent(m.1)
            let marker = indent == 0 ? "•" : (indent == 1 ? "◦" : "▪")
            return (.unordered, indent, marker, nil, String(m.2))
        }
        if let m = line.firstMatch(of: /^([ \t]*)(\d+)([.)])[ \t]+(.*)$/) {
            return (.ordered, computeIndent(m.1), "\(m.2)\(m.3)", nil, String(m.4))
        }
        if let m = line.firstMatch(of: /^([ \t]*)(\d+)(、)[ \t]*(.*)$/) {
            return (.ordered, computeIndent(m.1), "\(m.2)\(m.3)", nil, String(m.4))
        }
        return nil
    }

    private static func parseTableDelimiter(_ line: String) -> [TableAlign]? {
        guard line.contains("-") else { return nil }
        let cells = splitTableRow(line)
        guard !cells.isEmpty else { return nil }
        if cells.count == 1, !line.contains("|") { return nil }
        var out: [TableAlign] = []
        for raw in cells {
            let c = raw.trimmingCharacters(in: .whitespaces)
            guard c.firstMatch(of: /^:?-{1,}:?$/) != nil else { return nil }
            let left = c.hasPrefix(":")
            let right = c.hasSuffix(":")
            if left && right { out.append(.center) }
            else if right { out.append(.right) }
            else { out.append(.left) }
        }
        return out.isEmpty ? nil : out
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|"), !s.hasSuffix(#"\|"#) { s.removeLast() }
        let chars = Array(s)
        var cells: [String] = []
        var cur = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count, chars[i + 1] == "|" {
                cur.append("|")
                i += 2
                continue
            }
            if chars[i] == "|" {
                cells.append(cur.trimmingCharacters(in: .whitespaces))
                cur = ""
                i += 1
                continue
            }
            cur.append(chars[i])
            i += 1
        }
        cells.append(cur.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func parseParagraphLines(_ lines: [String]) -> [Inline] {
        var out: [Inline] = []
        for (idx, rawLine) in lines.enumerated() {
            if idx > 0 { out.append(.softBreak) }
            var line = rawLine
            if line.hasSuffix("  ") {
                line = String(line.reversed().drop(while: { $0 == " " }).reversed())
            } else if line.hasSuffix("\\"), idx + 1 < lines.count {
                line.removeLast()
            }
            parseInlineCore(Array(line), start: 0, end: line.count, into: &out, depth: 0)
        }
        return out
    }

    private static func isAsciiWordChar(_ c: Character) -> Bool {
        guard let v = c.asciiValue else { return false }
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
    }

    private static func isEscapable(_ c: Character) -> Bool {
        #"\\`*_{}[]()#+-.!~=>|<"#.contains(c)
    }

    private static func findMatchingBackticks(_ chars: [Character], from: Int, end: Int, count: Int) -> Int? {
        var i = from
        while i < end {
            if chars[i] == "`" {
                var run = 0
                while i + run < end, chars[i + run] == "`" { run += 1 }
                if run == count { return i }
                i += run
                continue
            }
            i += 1
        }
        return nil
    }

    private static func findClosingDelimiter(_ chars: [Character], from: Int, end: Int, delim: [Character], wordBoundary: Bool) -> Int? {
        guard from < end, !chars[from].isWhitespace else { return nil }
        let dLen = delim.count
        var i = from
        while i <= end - dLen {
            if chars[i] == "\\", i + 1 < end { i += 2; continue }
            if chars[i] == "`" {
                var run = 0
                while i + run < end, chars[i + run] == "`" { run += 1 }
                if let close = findMatchingBackticks(chars, from: i + run, end: end, count: run) {
                    i = close + run
                } else {
                    i += run
                }
                continue
            }
            var matched = true
            for k in 0 ..< dLen where chars[i + k] != delim[k] {
                matched = false
                break
            }
            if matched, i > from, !chars[i - 1].isWhitespace {
                let after = i + dLen
                if !wordBoundary || after >= end || !isAsciiWordChar(chars[after]) {
                    return i
                }
            }
            i += 1
        }
        return nil
    }

    private static func findSingleClosingChar(_ chars: [Character], from: Int, end: Int, marker: Character, wordBoundary: Bool) -> Int? {
        var i = from
        while i < end {
            if chars[i] == "\\", i + 1 < end { i += 2; continue }
            if chars[i] == "`" {
                var run = 0
                while i + run < end, chars[i + run] == "`" { run += 1 }
                if let close = findMatchingBackticks(chars, from: i + run, end: end, count: run) {
                    i = close + run
                } else {
                    i += run
                }
                continue
            }
            if chars[i] == marker {
                if i + 1 < end, chars[i + 1] == marker {
                    i += 2
                    continue
                }
                if i > from, !chars[i - 1].isWhitespace {
                    let after = i + 1
                    if !wordBoundary || after >= end || !isAsciiWordChar(chars[after]) {
                        return i
                    }
                }
            }
            i += 1
        }
        return nil
    }

    private static func parseLinkOrImage(_ chars: [Character], openBracket: Int, end: Int) -> (labelStart: Int, labelEnd: Int, url: String, after: Int)? {
        var depth = 0
        var labelEnd = -1
        var i = openBracket + 1
        while i < end {
            if chars[i] == "\\", i + 1 < end { i += 2; continue }
            if chars[i] == "[" { depth += 1 }
            else if chars[i] == "]" {
                if depth == 0 { labelEnd = i; break }
                depth -= 1
            }
            i += 1
        }
        guard labelEnd >= 0, labelEnd + 1 < end, chars[labelEnd + 1] == "(" else { return nil }
        var parenDepth = 0
        let uStart = labelEnd + 2
        var uEnd = -1
        var j = uStart
        while j < end {
            if chars[j] == "\\", j + 1 < end { j += 2; continue }
            if chars[j] == "(" { parenDepth += 1 }
            else if chars[j] == ")" {
                if parenDepth == 0 { uEnd = j; break }
                parenDepth -= 1
            }
            j += 1
        }
        guard uEnd > uStart else { return nil }
        var rawDest = String(chars[uStart ..< uEnd]).trimmingCharacters(in: .whitespaces)
        if rawDest.hasPrefix("<"), let gt = rawDest.firstIndex(of: ">") {
            rawDest = String(rawDest[rawDest.index(after: rawDest.startIndex) ..< gt])
        } else if let sp = rawDest.firstIndex(where: { $0 == " " || $0 == "\t" }) {
            rawDest = String(rawDest[..<sp])
        }
        guard !rawDest.isEmpty else { return nil }
        return (openBracket + 1, labelEnd, rawDest, uEnd + 1)
    }

    private static func parseInlineCore(_ chars: [Character], start: Int, end: Int, into out: inout [Inline], depth: Int) {
        if depth > 8 {
            if start < end { out.append(.text(String(chars[start ..< end]))) }
            return
        }
        var plain = ""
        func flushPlain() {
            if !plain.isEmpty {
                out.append(.text(plain))
                plain = ""
            }
        }
        var i = start
        while i < end {
            let ch = chars[i]

            // 1. Backslash escape
            if ch == "\\", i + 1 < end, isEscapable(chars[i + 1]) {
                plain.append(chars[i + 1])
                i += 2
                continue
            }

            // 2. Code span (`...` or ``...``)
            if ch == "`" {
                var run = 0
                while i + run < end, chars[i + run] == "`" { run += 1 }
                if let close = findMatchingBackticks(chars, from: i + run, end: end, count: run) {
                    flushPlain()
                    var code = String(chars[(i + run) ..< close])
                    if code.count >= 2, code.first == " ", code.last == " ", !code.allSatisfy({ $0 == " " }) {
                        code.removeFirst()
                        code.removeLast()
                    }
                    out.append(.codeSpan(code))
                    i = close + run
                    continue
                }
                plain.append(contentsOf: chars[i ..< (i + run)])
                i += run
                continue
            }

            // 3. Image `![alt](url)`
            if ch == "!", i + 1 < end, chars[i + 1] == "[",
               let img = parseLinkOrImage(chars, openBracket: i + 1, end: end) {
                flushPlain()
                out.append(.image(String(chars[img.labelStart ..< img.labelEnd]), img.url))
                i = img.after
                continue
            }

            // 4. Footnote ref `[^1]` or Link `[label](url)`
            if ch == "[" {
                if i + 1 < end, chars[i + 1] == "^",
                   let closeBracket = chars[(i + 2) ..< end].firstIndex(of: "]"),
                   closeBracket > i + 2 {
                    let fnLabel = String(chars[(i + 2) ..< closeBracket]).trimmingCharacters(in: .whitespaces)
                    if !fnLabel.isEmpty, !fnLabel.contains(" ") {
                        flushPlain()
                        out.append(.footnoteRef(fnLabel))
                        i = closeBracket + 1
                        continue
                    }
                }
                if let link = parseLinkOrImage(chars, openBracket: i, end: end) {
                    flushPlain()
                    var labelNodes: [Inline] = []
                    parseInlineCore(chars, start: link.labelStart, end: link.labelEnd, into: &labelNodes, depth: depth + 1)
                    out.append(.link(labelNodes, link.url))
                    i = link.after
                    continue
                }
            }

            // 5. Autolink `<https://...>` / lightweight inline HTML
            if ch == "<", let gt = chars[(i + 1) ..< end].firstIndex(of: ">"), gt > i + 1 {
                let inside = String(chars[(i + 1) ..< gt])
                let lower = inside.lowercased()
                if (lower.hasPrefix("http://") || lower.hasPrefix("https://")), !inside.contains(where: \.isWhitespace) {
                    flushPlain()
                    out.append(.link([.text(inside)], inside))
                    i = gt + 1
                    continue
                }
                if inside.contains("@"), !inside.contains(where: \.isWhitespace), inside.contains(".") {
                    flushPlain()
                    out.append(.link([.text(inside)], "mailto:\(inside)"))
                    i = gt + 1
                    continue
                }
                let tag = lower.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                if tag == "br" {
                    flushPlain()
                    out.append(.softBreak)
                    i = gt + 1
                    continue
                }
                if ["u", "mark", "sup", "sub", "s", "del", "b", "strong", "i", "em", "code"].contains(tag) {
                    let tail = String(chars[(gt + 1) ..< end])
                    let closeTag = "</\(tag)>"
                    if let closeRange = tail.range(of: closeTag, options: .caseInsensitive) {
                        let innerLen = tail.distance(from: tail.startIndex, to: closeRange.lowerBound)
                        let innerStart = gt + 1
                        let innerEnd = innerStart + innerLen
                        flushPlain()
                        if tag == "code" {
                            out.append(.codeSpan(String(chars[innerStart ..< innerEnd])))
                        } else if tag == "sup" {
                            out.append(.superText(String(chars[innerStart ..< innerEnd])))
                        } else if tag == "sub" {
                            out.append(.subText(String(chars[innerStart ..< innerEnd])))
                        } else {
                            var children: [Inline] = []
                            parseInlineCore(chars, start: innerStart, end: innerEnd, into: &children, depth: depth + 1)
                            switch tag {
                            case "u": out.append(.underline(children))
                            case "mark": out.append(.highlight(children))
                            case "s", "del": out.append(.strike(children))
                            case "b", "strong": out.append(.strong(children))
                            default: out.append(.emphasis(children))
                            }
                        }
                        i = innerEnd + closeTag.count
                        continue
                    }
                }
            }

            // 6. Bare URL `https://...`
            if (ch == "h" || ch == "H"), i + 7 < end {
                let tail = String(chars[i ..< end])
                if let m = tail.prefixMatch(of: /https?:\/\/[^\s<>()""'，。；：！？、】）》]+/) {
                    let url = String(m.0).trimmingCharacters(in: CharacterSet(charactersIn: ".,;!?"))
                    if url.count >= 10 {
                        flushPlain()
                        out.append(.link([.text(url)], url))
                        i += url.count
                        continue
                    }
                }
            }

            // 7. Bold + Italic `***...***` or `___...___`
            if (ch == "*" || ch == "_"), i + 2 < end, chars[i + 1] == ch, chars[i + 2] == ch {
                let blocked = ch == "_" && i > start && isAsciiWordChar(chars[i - 1])
                if !blocked, let close = findClosingDelimiter(chars, from: i + 3, end: end, delim: [ch, ch, ch], wordBoundary: ch == "_"), close > i + 3 {
                    flushPlain()
                    var inner: [Inline] = []
                    parseInlineCore(chars, start: i + 3, end: close, into: &inner, depth: depth + 1)
                    out.append(.strong([.emphasis(inner)]))
                    i = close + 3
                    continue
                }
            }

            // 8. Bold `**...**` or `__...__`
            if (ch == "*" || ch == "_"), i + 1 < end, chars[i + 1] == ch {
                let blocked = ch == "_" && i > start && isAsciiWordChar(chars[i - 1])
                if !blocked, let close = findClosingDelimiter(chars, from: i + 2, end: end, delim: [ch, ch], wordBoundary: ch == "_"), close > i + 2 {
                    flushPlain()
                    var inner: [Inline] = []
                    parseInlineCore(chars, start: i + 2, end: close, into: &inner, depth: depth + 1)
                    out.append(.strong(inner))
                    i = close + 2
                    continue
                }
            }

            // 9. Strikethrough `~~...~~`
            if ch == "~", i + 1 < end, chars[i + 1] == "~",
               let close = findClosingDelimiter(chars, from: i + 2, end: end, delim: ["~", "~"], wordBoundary: false), close > i + 2 {
                flushPlain()
                var inner: [Inline] = []
                parseInlineCore(chars, start: i + 2, end: close, into: &inner, depth: depth + 1)
                out.append(.strike(inner))
                i = close + 2
                continue
            }

            // 10. Highlight `==...==`
            if ch == "=", i + 1 < end, chars[i + 1] == "=",
               let close = findClosingDelimiter(chars, from: i + 2, end: end, delim: ["=", "="], wordBoundary: false), close > i + 2 {
                flushPlain()
                var inner: [Inline] = []
                parseInlineCore(chars, start: i + 2, end: close, into: &inner, depth: depth + 1)
                out.append(.highlight(inner))
                i = close + 2
                continue
            }

            // 11. Italic `*...*` or `_..._`
            if (ch == "*" || ch == "_"), (i + 1 >= end || chars[i + 1] != ch) {
                let blocked = ch == "_" && i > start && isAsciiWordChar(chars[i - 1])
                if !blocked, i + 1 < end, !chars[i + 1].isWhitespace,
                   let close = findSingleClosingChar(chars, from: i + 1, end: end, marker: ch, wordBoundary: ch == "_"), close > i + 1 {
                    flushPlain()
                    var inner: [Inline] = []
                    parseInlineCore(chars, start: i + 1, end: close, into: &inner, depth: depth + 1)
                    out.append(.emphasis(inner))
                    i = close + 1
                    continue
                }
            }

            plain.append(ch)
            i += 1
        }
        flushPlain()
    }
}

/// Renders user or AI-saved Markdown inside reading notes cleanly (headings H1–H6, nested unordered/ordered/task
/// lists, nested blockquotes & callouts, fenced code blocks, GFM tables, horizontal rules, footnotes, bold,
/// italic, bold+italic, strikethrough, `==highlight==`, inline code, links, and escapes) while leaving plain-text
/// thoughts completely clean.
struct NoteRichText: View {
    let text: String
    var size: CGFloat = 12.8
    var clamped: Bool = false
    var color: Color = YYColor.t1.opacity(0.92)
    var accent: Color = YYTint.standard.accent

    private struct InlineStyle {
        var bold = false
        var italic = false
        var strike = false
        var underline = false
        var highlight = false
        var muted = false
    }

    private static var parsedBlockCache: [String: [NoteMarkdown.Block]] = [:]

    private static func cachedBlocks(for text: String) -> [NoteMarkdown.Block] {
        if let hit = parsedBlockCache[text] { return hit }
        let parsed = NoteMarkdown.parse(text)
        if parsedBlockCache.count >= 256 { parsedBlockCache.removeAll(keepingCapacity: true) }
        parsedBlockCache[text] = parsed
        return parsed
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
            let blocks = Self.cachedBlocks(for: text)
            if blocks.isEmpty {
                Text(NoteMarkdown.normalizeNewlines(text))
                    .font(.yy(size: size))
                    .foregroundStyle(color)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                blocksView(blocks, bodyColor: color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func blocksView(_ blocks: [NoteMarkdown.Block], bodyColor: Color) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { idx, block in
                    blockView(block, index: idx, bodyColor: bodyColor)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        )
    }

    @ViewBuilder
    private func blockView(_ block: NoteMarkdown.Block, index idx: Int, bodyColor: Color) -> some View {
        switch block {
        case .heading(let level, let inlines):
            let hSize: CGFloat = switch level {
            case 1: size + 3.4
            case 2: size + 2.0
            case 3: size + 1.0
            case 4: size + 0.3
            default: size
            }
            Text(Self.renderInlines(inlines, size: hSize, accent: accent, base: InlineStyle(bold: true)))
                .font(.yy(size: hSize, weight: level == 1 ? .bold : .semibold))
                .foregroundStyle(level >= 5 ? YYColor.t2 : YYColor.t1)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, idx > 0 ? (level <= 2 ? 4 : 2) : 0)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .paragraph(let inlines):
            Text(Self.renderInlines(inlines, size: size, accent: accent))
                .font(.yy(size: size))
                .foregroundStyle(bodyColor)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .listItem(let kind, let indent, let marker, let checked, let inlines):
            HStack(alignment: .top, spacing: 6) {
                switch kind {
                case .task:
                    let done = checked == true
                    Image(systemName: done ? "checkmark.square.fill" : "square")
                        .font(.system(size: max(11, size - 0.5), weight: .medium))
                        .foregroundStyle(done ? accent : YYColor.t3)
                        .padding(.top, 2)
                    Text(Self.renderInlines(inlines, size: size, accent: accent, base: InlineStyle(strike: done, muted: done)))
                        .font(.yy(size: size))
                        .foregroundStyle(done ? YYColor.t3 : bodyColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .ordered:
                    Text(marker)
                        .font(.yy(size: max(11, size - 0.3), weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .frame(minWidth: 16, alignment: .trailing)
                    Text(Self.renderInlines(inlines, size: size, accent: accent))
                        .font(.yy(size: size))
                        .foregroundStyle(bodyColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .unordered:
                    Text(marker)
                        .font(.yy(size: size, weight: .bold))
                        .foregroundStyle(indent == 0 ? accent : YYColor.t2)
                        .frame(width: 11, alignment: .center)
                    Text(Self.renderInlines(inlines, size: size, accent: accent))
                        .font(.yy(size: size))
                        .foregroundStyle(bodyColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.leading, CGFloat(indent) * 16)

        case .blockQuote(let children, let calloutType, let calloutTitle):
            if let calloutType {
                let calloutColor: Color = switch calloutType {
                case "TIP": YYColor.ok
                case "WARNING": YYColor.warn
                case "CAUTION", "DANGER": YYColor.danger
                default: accent
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(calloutTitle ?? calloutType)
                        .font(.yy(size: max(11.5, size - 0.6), weight: .semibold))
                        .foregroundStyle(calloutColor)
                    if !children.isEmpty {
                        blocksView(children, bodyColor: YYColor.t2)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(calloutColor.opacity(0.08), in: .rect(cornerRadius: 6))
                .overlay(alignment: .leading) {
                    UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6)
                        .fill(calloutColor)
                        .frame(width: 3)
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    Capsule()
                        .fill(accent.opacity(0.45))
                        .frame(width: 2.5)
                        .padding(.vertical, 2)
                    blocksView(children, bodyColor: YYColor.t2)
                }
                .fixedSize(horizontal: false, vertical: true)
            }

        case .codeBlock(let language, let code):
            VStack(alignment: .leading, spacing: 4) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(.yy(size: 10.5, design: .monospaced))
                        .foregroundStyle(YYColor.t3)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code)
                        .font(.yy(size: max(11, size - 1.1), design: .monospaced))
                        .foregroundStyle(YYColor.t1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(YYColor.inset, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(YYColor.line, lineWidth: 0.75))

        case .table(let alignments, let headers, let rows):
            tableView(alignments: alignments, headers: headers, rows: rows, bodyColor: bodyColor)

        case .horizontalRule:
            Rectangle()
                .fill(YYColor.line)
                .frame(height: 1)
                .padding(.vertical, 3)

        case .footnoteDef(let label, let inlines):
            HStack(alignment: .top, spacing: 6) {
                Text("[\(label)]")
                    .font(.yy(size: max(10.5, size - 1.5), weight: .semibold))
                    .foregroundStyle(accent)
                Text(Self.renderInlines(inlines, size: max(11.5, size - 1), accent: accent))
                    .font(.yy(size: max(11.5, size - 1)))
                    .foregroundStyle(YYColor.t2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func tableView(
        alignments: [NoteMarkdown.TableAlign],
        headers: [[NoteMarkdown.Inline]],
        rows: [[[NoteMarkdown.Inline]]],
        bodyColor: Color
    ) -> some View {
        let cellSize = max(11.5, size - 0.8)
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { col, cell in
                        let align = col < alignments.count ? alignments[col] : .left
                        Text(Self.renderInlines(cell, size: cellSize, accent: accent, base: InlineStyle(bold: true)))
                            .font(.yy(size: cellSize, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                            .multilineTextAlignment(textAlignment(align))
                            .frame(minWidth: 52, maxWidth: .infinity, alignment: frameAlignment(align))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(YYColor.inset)
                            .overlay(alignment: .leading) {
                                if col > 0 { Rectangle().fill(YYColor.line).frame(width: 0.75) }
                            }
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { col, cell in
                            let align = col < alignments.count ? alignments[col] : .left
                            Text(Self.renderInlines(cell, size: cellSize, accent: accent))
                                .font(.yy(size: cellSize))
                                .foregroundStyle(bodyColor)
                                .multilineTextAlignment(textAlignment(align))
                                .frame(minWidth: 52, maxWidth: .infinity, alignment: frameAlignment(align))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .overlay(alignment: .top) { Rectangle().fill(YYColor.line).frame(height: 0.75) }
                                .overlay(alignment: .leading) {
                                    if col > 0 { Rectangle().fill(YYColor.line).frame(width: 0.75) }
                                }
                        }
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(YYColor.line, lineWidth: 0.75))
        }
    }

    private func frameAlignment(_ a: NoteMarkdown.TableAlign) -> SwiftUI.Alignment {
        switch a {
        case .left: .leading
        case .center: .center
        case .right: .trailing
        }
    }

    private func textAlignment(_ a: NoteMarkdown.TableAlign) -> TextAlignment {
        switch a {
        case .left: .leading
        case .center: .center
        case .right: .trailing
        }
    }

    static func inlineAttributed(_ text: String, size: CGFloat, accent: Color) -> AttributedString {
        renderInlines(NoteMarkdown.parseInlines(text), size: size, accent: accent)
    }

    static func attributed(_ text: String, size: CGFloat, accent: Color) -> AttributedString {
        let blocks = NoteMarkdown.parse(text)
        guard !blocks.isEmpty else { return AttributedString(NoteMarkdown.normalizeNewlines(text)) }
        var out = AttributedString()
        var needBreak = false
        func appendBlock(_ block: NoteMarkdown.Block) {
            if case .horizontalRule = block { return }
            if needBreak { out += AttributedString("\n") }
            needBreak = true
            switch block {
            case .heading(_, let inlines):
                out += renderInlines(inlines, size: size + 0.6, accent: accent, base: InlineStyle(bold: true))
            case .paragraph(let inlines):
                out += renderInlines(inlines, size: size, accent: accent)
            case .listItem(let kind, let indent, let marker, let checked, let inlines):
                let pad = indent > 0 ? String(repeating: "  ", count: indent) : ""
                var prefix = AttributedString("\(pad)\(marker)\u{00A0}")
                prefix.font = .yy(size: size, weight: .semibold)
                prefix.foregroundColor = accent
                out += prefix
                let done = kind == .task && checked == true
                out += renderInlines(inlines, size: size, accent: accent, base: InlineStyle(strike: done, muted: done))
            case .blockQuote(let children, _, _):
                var bar = AttributedString("▎\u{00A0}")
                bar.foregroundColor = YYColor.t3
                out += bar
                var innerFirst = true
                for child in children {
                    if !innerFirst { out += AttributedString("\n") }
                    innerFirst = false
                    needBreak = false
                    appendBlock(child)
                }
                needBreak = true
            case .codeBlock(_, let code):
                var part = AttributedString(code.replacingOccurrences(of: "\n", with: " "))
                part.font = .yy(size: max(10.5, size - 1), design: .monospaced)
                part.backgroundColor = YYColor.inset
                out += part
            case .table(_, let headers, _):
                for (c, cell) in headers.enumerated() {
                    if c > 0 { out += AttributedString(" · ") }
                    out += renderInlines(cell, size: size, accent: accent, base: InlineStyle(bold: true))
                }
            case .horizontalRule:
                break
            case .footnoteDef(let label, let inlines):
                var tag = AttributedString("[\(label)] ")
                tag.font = .yy(size: max(10.5, size - 1), weight: .semibold)
                tag.foregroundColor = accent
                out += tag
                out += renderInlines(inlines, size: size, accent: accent, base: InlineStyle(muted: true))
            }
        }
        for block in blocks { appendBlock(block) }
        return out
    }

    private static func renderInlines(_ inlines: [NoteMarkdown.Inline], size: CGFloat, accent: Color, base: InlineStyle = InlineStyle()) -> AttributedString {
        var out = AttributedString()
        appendInlines(inlines, style: base, size: size, accent: accent, into: &out)
        return out
    }

    private static func appendInlines(_ inlines: [NoteMarkdown.Inline], style: InlineStyle, size: CGFloat, accent: Color, into out: inout AttributedString) {
        for node in inlines {
            switch node {
            case .text(let s):
                var part = AttributedString(s)
                if style.bold && style.italic {
                    part.font = .yy(size: size, weight: .semibold).italic()
                } else if style.bold {
                    part.font = .yy(size: size, weight: .semibold)
                } else if style.italic {
                    part.font = .yy(size: size).italic()
                }
                if style.strike {
                    part.strikethroughStyle = .single
                    part.foregroundColor = YYColor.t3
                } else if style.muted {
                    part.foregroundColor = YYColor.t3
                }
                if style.underline {
                    part.underlineStyle = .single
                }
                if style.highlight {
                    part.backgroundColor = YYColor.mkY
                    part.foregroundColor = YYColor.t1
                }
                out += part

            case .strong(let children):
                var next = style; next.bold = true
                appendInlines(children, style: next, size: size, accent: accent, into: &out)

            case .emphasis(let children):
                var next = style; next.italic = true
                appendInlines(children, style: next, size: size, accent: accent, into: &out)

            case .strike(let children):
                var next = style; next.strike = true
                appendInlines(children, style: next, size: size, accent: accent, into: &out)

            case .highlight(let children):
                var next = style; next.highlight = true
                appendInlines(children, style: next, size: size, accent: accent, into: &out)

            case .underline(let children):
                var next = style; next.underline = true
                appendInlines(children, style: next, size: size, accent: accent, into: &out)

            case .codeSpan(let code):
                var part = AttributedString(" \(code) ")
                part.font = .yy(size: max(10.5, size - 1), design: .monospaced)
                part.backgroundColor = YYColor.inset
                part.foregroundColor = accent
                if style.strike { part.strikethroughStyle = .single }
                out += part

            case .link(let label, let rawUrl):
                var linkStr = AttributedString()
                var next = style; next.underline = true
                appendInlines(label, style: next, size: size, accent: accent, into: &linkStr)
                linkStr.foregroundColor = accent
                if let url = NoteMarkdown.safeLinkURL(rawUrl) {
                    linkStr.link = url
                }
                out += linkStr

            case .image(let alt, let rawUrl):
                let label = alt.trimmingCharacters(in: .whitespaces).isEmpty ? "[图片]" : "[图片: \(alt)]"
                var part = AttributedString(label)
                part.font = .yy(size: max(11, size - 0.8))
                if let url = NoteMarkdown.safeLinkURL(rawUrl) {
                    part.foregroundColor = accent
                    part.link = url
                } else {
                    part.foregroundColor = YYColor.t3
                }
                out += part

            case .footnoteRef(let label):
                var part = AttributedString("[\(label)]")
                part.font = .yy(size: max(10, size - 2), weight: .semibold)
                part.foregroundColor = accent
                out += part

            case .superText(let s):
                var part = AttributedString(s)
                part.font = .yy(size: max(9.5, size - 2.5))
                part.baselineOffset = size * 0.28
                out += part

            case .subText(let s):
                var part = AttributedString(s)
                part.font = .yy(size: max(9.5, size - 2.5))
                part.baselineOffset = -size * 0.16
                out += part

            case .softBreak:
                out += AttributedString("\n")
            }
        }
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
    private var tint: YYTint { YYTint.resolve(tintID) }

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
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(YYColor.inset, in: .capsule)

                    Text(focusMode ? String(localized: "专注写作室") : (mark.note == nil ? String(localized: "写想法") : String(localized: "编辑想法")))
                        .font(YYUI.font(14, .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)

                    if isDirty {
                        Text("· 未保存")
                            .font(YYUI.font(11))
                            .foregroundStyle(YYColor.warn)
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
                    .accessibilityLabel("关闭")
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
                        Button("删除想法", role: .destructive) { confirming = YYConfirm(title: String(localized: "删除这条想法？"), message: String(localized: "划线还在，只删写下的想法。"), button: String(localized: "删除")) { save(nil) } }
                            .font(YYUI.font(12, .medium))
                            .foregroundStyle(YYColor.danger)
                            .buttonStyle(.plain)
                    }
                    if onStyleChange == nil {
                        Text(String(localized: "\(text.count) 字"))
                            .font(YYUI.font(11.5).monospacedDigit())
                            .foregroundStyle(YYColor.t3)
                    }
                    OfflineVoiceMicButton(compact: true) { spoken in
                        if text.isEmpty {
                            text = spoken
                        } else {
                            text += (text.hasSuffix("\n") || text.hasSuffix(" ") ? "" : " ") + spoken
                        }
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
