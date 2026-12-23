import SwiftUI

/// The panels' sizes: the Mac's points, a little larger on iPhone so they sit with its rows.
enum PanelScale {
    #if os(macOS)
    static let k: CGFloat = 1
    #else
    static let k: CGFloat = 1.1
    #endif
}

/// "这台 Mac", "这台 iPhone": the device's own, as the settings call it.
@MainActor enum SettingsDevice {
    static var name: String {
        #if os(macOS)
        String(localized: "这台 Mac")
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? String(localized: "这台 iPad") : String(localized: "这台 iPhone")
        #endif
    }
}

// The right column's typing pieces: a key is typed
// straight into its row, no box, no sheet; once it looks whole it's tried on its own, and the
// row says how that went. No 连接, no 取消, no 粘贴 or 👁 buttons: ⌘V pastes, Esc puts it back.

/// A row of a `PanelCard` that is typed into: its name on the left, the words on the right.
/// Lit softly while typing in it; red when what's in it didn't work.
struct PanelField: View {
    let label: String
    @Binding var text: String
    var prompt = ""
    var secure = false
    var revealable = false
    var mono = true
    var bad = false
    var autofocus = false
    var submit: () -> Void = {}
    var cancel: (() -> Void)?
    var blur: (() -> Void)?
    @FocusState private var focused: Bool
    @State private var revealed = false
    #if os(macOS)
    @State private var secretFocused = false
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }
    #endif

    private var masked: Bool { secure && !revealed }

    private var isFocused: Bool {
        #if os(macOS)
        masked ? secretFocused : focused
        #else
        focused
        #endif
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(label).font(.yy(size: PanelScale.k * 12.5)).foregroundStyle(bad ? YYColor.danger : YYColor.t1).fixedSize()
            // Not being typed in, a long address shows its two ends, not its start cut off.
            let shown = !isFocused && !secure && !text.isEmpty
            ZStack(alignment: .trailing) {
                #if os(macOS)
                if masked {
                    if text.isEmpty {
                        Text(verbatim: prompt)
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                    }
                    MacSecretField(
                        text: $text,
                        focused: $secretFocused,
                        mono: mono,
                        accentColor: tint.accent,
                        scheme: scheme,
                        onSubmit: submit,
                        onCancel: cancel
                    )
                    .frame(height: ceil(YYUI.s(12) * 1.45) + 4)
                } else {
                    TextField("", text: $text, prompt: Text(verbatim: prompt).foregroundStyle(YYColor.t3))
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .onSubmit(submit)
                        .onKeyPress(.escape) {
                            guard let cancel else { return .ignored }
                            cancel()
                            return .handled
                        }
                        .opacity(shown ? 0 : 1)
                }
                #else
                Group {
                    if masked {
                        SecureField("", text: $text, prompt: Text(verbatim: prompt).foregroundStyle(YYColor.t3))
                    } else {
                        TextField("", text: $text, prompt: Text(verbatim: prompt).foregroundStyle(YYColor.t3))
                    }
                }
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($focused)
                .onSubmit(submit)
                .onKeyPress(.escape) {
                    guard let cancel else { return .ignored }
                    cancel()
                    return .handled
                }
                .opacity(shown ? 0 : 1)
                #endif
                if shown {
                    Text(verbatim: text).lineLimit(1).truncationMode(.middle).allowsHitTesting(false)
                }
            }
            .font(mono ? .yy(size: PanelScale.k * 12, design: .monospaced) : .yy(size: PanelScale.k * 12.5))
            .foregroundStyle(YYColor.t1)
            if secure && revealable {
                Button {
                    let wasFocused = isFocused
                    revealed.toggle()
                    if wasFocused {
                        #if os(macOS)
                        if masked { secretFocused = true } else { focused = true }
                        #else
                        focused = true
                        #endif
                    }
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                        .font(.yy(size: PanelScale.k * 11))
                        .foregroundStyle(YYColor.t3)
                        .frame(width: 20, height: 20)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(revealed ? String(localized: "隐藏密码") : String(localized: "显示密码"))
                .accessibilityLabel(revealed ? String(localized: "隐藏密码") : String(localized: "显示密码"))
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 38 * PanelScale.k)
        // Wrong: only its name turns red, so two wrong rows never stack into one red block.
        .background(isFocused ? YYColor.t1.opacity(0.05) : .clear, in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .onTapGesture {
            #if os(macOS)
            if masked { secretFocused = true } else { focused = true }
            #else
            focused = true
            #endif
        }
        .onChange(of: isFocused) { was, now in
            if was, !now { blur?() }
        }
        // A moment late: a sheet hands the first field the focus once it's up, after this.
        .task {
            guard autofocus else { return }
            try? await Task.sleep(for: .milliseconds(250))
            #if os(macOS)
            if masked { secretFocused = true } else { focused = true }
            #else
            focused = true
            #endif
        }
    }
}

#if os(macOS)
/// Single-line masked input for API keys & tokens on macOS.
/// Uses a regular `NSTextView` with glyph masking instead of `NSSecureTextField`, so macOS
/// Passwords AutoFill never attaches to API key fields (nor shows broken AutoFill popovers).
struct MacSecretField: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var mono = true
    var alignment: NSTextAlignment = .right
    var fontSize: CGFloat? = nil
    var accentColor: Color = YYTint.standard.accent
    var scheme: ColorScheme = .light
    var onSubmit: () -> Void = {}
    var onCancel: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, focused: $focused, onSubmit: onSubmit, onCancel: onCancel)
    }

    func makeNSView(context: Context) -> SecretFieldScrollView {
        let scroll = SecretFieldScrollView()
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets()

        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        layoutManager.delegate = context.coordinator
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(containerSize: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        container.lineFragmentPadding = alignment == .left ? 0 : 2
        layoutManager.addTextContainer(container)

        let tv = SecretNSTextView(frame: .zero, textContainer: container)
        tv.isHorizontallyResizable = true
        tv.isVerticallyResizable = false
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.allowsUndo = true
        tv.isRichText = false
        tv.importsGraphics = false
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.allowsCharacterPickerTouchBarItem = false
        tv.textContainerInset = NSSize(width: 0, height: 2)
        tv.delegate = context.coordinator

        applyStyling(to: tv)
        tv.string = text

        tv.onFocusChange = { [weak coordinator = context.coordinator] isFocused in
            DispatchQueue.main.async {
                guard let coordinator, coordinator.focused.wrappedValue != isFocused else { return }
                coordinator.focused.wrappedValue = isFocused
            }
        }

        scroll.documentView = tv
        return scroll
    }

    func updateNSView(_ scroll: SecretFieldScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.text = $text
        coordinator.focused = $focused
        coordinator.onSubmit = onSubmit
        coordinator.onCancel = onCancel

        guard let tv = scroll.documentView as? SecretNSTextView else { return }
        applyStyling(to: tv)

        if tv.string != text, !tv.hasMarkedText() {
            tv.string = text
            let end = (text as NSString).length
            tv.setSelectedRange(NSRange(location: end, length: 0))
            tv.scrollRangeToVisible(NSRange(location: end, length: 0))
        }

        if focused, scroll.window?.firstResponder !== tv {
            DispatchQueue.main.async {
                guard let window = scroll.window, window.firstResponder !== tv else { return }
                window.makeFirstResponder(tv)
                let end = (tv.string as NSString).length
                tv.setSelectedRange(NSRange(location: end, length: 0))
            }
        }
    }

    private func applyStyling(to tv: NSTextView) {
        let size = fontSize ?? (mono ? YYUI.s(12) : YYUI.s(12.5))
        let font: NSFont = mono
            ? .monospacedSystemFont(ofSize: size, weight: .regular)
            : .systemFont(ofSize: size)
        let ink = NSColor(YYColor.t1)
        let para = NSMutableParagraphStyle()
        para.alignment = alignment
        para.lineBreakMode = .byClipping

        if tv.font != font { tv.font = font }
        tv.textColor = ink
        tv.insertionPointColor = NSColor(accentColor)
        tv.alignment = alignment
        tv.defaultParagraphStyle = para
        tv.typingAttributes = [
            .font: font,
            .foregroundColor: ink,
            .paragraphStyle: para,
        ]
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSLayoutManagerDelegate {
        var text: Binding<String>
        var focused: Binding<Bool>
        var onSubmit: () -> Void
        var onCancel: (() -> Void)?

        init(text: Binding<String>, focused: Binding<Bool>, onSubmit: @escaping () -> Void, onCancel: (() -> Void)?) {
            self.text = text
            self.focused = focused
            self.onSubmit = onSubmit
            self.onCancel = onCancel
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            let raw = tv.string
            // API keys are single-line: strip accidental newlines on paste.
            if raw.contains(where: \.isNewline) {
                let clean = raw.filter { !$0.isNewline }
                tv.string = clean
                let end = (clean as NSString).length
                tv.setSelectedRange(NSRange(location: end, length: 0))
                if text.wrappedValue != clean { text.wrappedValue = clean }
            } else if text.wrappedValue != raw {
                text.wrappedValue = raw
            }
            tv.scrollRangeToVisible(tv.selectedRange())
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() { return false }
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                if let onCancel {
                    onCancel()
                    return true
                }
                return false
            case #selector(NSResponder.insertTab(_:)):
                textView.window?.selectNextKeyView(textView)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                textView.window?.selectPreviousKeyView(textView)
                return true
            default:
                return false
            }
        }

        func layoutManager(
            _ layoutManager: NSLayoutManager,
            shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
            properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
            characterIndexes charIndexes: UnsafePointer<Int>,
            font aFont: NSFont,
            forGlyphRange glyphRange: NSRange
        ) -> Int {
            let count = glyphRange.length
            guard count > 0 else { return 0 }
            var bulletChar: UniChar = 0x2022
            var bulletGlyph: CGGlyph = 0
            CTFontGetGlyphsForCharacters(aFont as CTFont, &bulletChar, &bulletGlyph, 1)
            let masked = [CGGlyph](repeating: bulletGlyph, count: count)
            masked.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                layoutManager.setGlyphs(base, properties: props, characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
            }
            return count
        }
    }
}

final class SecretFieldScrollView: NSScrollView {
    override func layout() {
        super.layout()
        guard let tv = documentView as? NSTextView else { return }
        let width = contentSize.width
        let height = contentSize.height
        if width > 0, abs(tv.minSize.width - width) > 0.5 || abs(tv.minSize.height - height) > 0.5 {
            tv.minSize = NSSize(width: width, height: height)
            if tv.frame.width < width || abs(tv.frame.height - height) > 0.5 {
                tv.frame.size = NSSize(width: max(tv.frame.width, width), height: height)
            }
        }
    }
}

private final class SecretNSTextView: NSTextView {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }

    override func copy(_ sender: Any?) {}
    override func cut(_ sender: Any?) {}
}
#endif

/// Multiline borderless editor for settings inspector cards (`CompanionPromptPanel`,
/// `CompanionGlobalPromptPanel`).
/// - macOS: backed by `NSTextView` so the insertion caret, placeholder, and typed text share the
///   exact same `NSLayoutManager` origin/metrics (flush with the section header above, no 5pt
///   `lineFragmentPadding` indent or 0pt-top-inset caret bug), and the vertical scrollbar only
///   appears as an auto-hiding overlay when content actually overflows `maxHeight`.
/// - iOS: uses vertical `TextField` so placeholder and caret align natively without `TextEditor`'s
///   default `(top: 8, leading: 5)` inset mismatch.
struct PanelTextEditor: View {
    @Binding var text: String
    let placeholder: String
    var minHeight: CGFloat = 110
    var maxHeight: CGFloat = 240
    @Binding var focused: Bool
    var onCommandReturn: (() -> Void)? = nil

    #if os(macOS)
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @State private var measuredHeight: CGFloat = 0
    private var tint: YYTint { YYTint.resolve(tintID) }

    private var resolvedFont: NSFont {
        let scaled = PanelScale.k * 12.5 * TextScale.shared.factor
        if let family = UITypography.shared.activeFamily {
            if let custom = NSFont(name: family, size: scaled) {
                return custom
            }
            if let custom = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: scaled) {
                return custom
            }
        }
        return .systemFont(ofSize: scaled)
    }
    #endif

    var body: some View {
        #if os(macOS)
        let effectiveHeight = min(max(measuredHeight, minHeight), maxHeight)
        MacPanelTextEditor(
            text: $text,
            focused: $focused,
            measuredHeight: $measuredHeight,
            placeholder: placeholder,
            minHeight: minHeight,
            maxHeight: maxHeight,
            font: resolvedFont,
            accentColor: tint.accent,
            scheme: scheme,
            onCommandReturn: onCommandReturn
        )
        .frame(height: effectiveHeight)
        // Compensate the 2pt textContainerInset so text & caret align flush with the header above
        // while keeping headroom inside the clip view so macOS's insertion indicator never clips.
        .padding(.horizontal, -2)
        .padding(.top, -2)
        #else
        PanelIOSTextEditor(
            text: $text,
            placeholder: placeholder,
            minHeight: minHeight,
            maxHeight: maxHeight,
            focused: $focused
        )
        #endif
    }
}

#if os(iOS)
private struct PanelIOSTextEditor: View {
    @Binding var text: String
    let placeholder: String
    let minHeight: CGFloat
    let maxHeight: CGFloat
    @Binding var focused: Bool
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let minLines = max(4, Int((minHeight / 20).rounded()))
        let maxLines = max(minLines + 2, Int((maxHeight / 20).rounded()))
        TextField(
            "",
            text: $text,
            prompt: Text(placeholder).foregroundStyle(YYColor.t3),
            axis: .vertical
        )
        .font(.yy(size: PanelScale.k * 12.5))
        .foregroundStyle(YYColor.t1)
        .lineLimit(minLines...maxLines)
        .focused($fieldFocused)
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
        .onAppear {
            if focused { fieldFocused = true }
        }
        .onChange(of: focused) { _, now in
            if fieldFocused != now { fieldFocused = now }
        }
        .onChange(of: fieldFocused) { _, now in
            if focused != now { focused = now }
        }
    }
}
#endif

#if os(macOS)
private struct MacPanelTextEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    @Binding var measuredHeight: CGFloat
    let placeholder: String
    let minHeight: CGFloat
    let maxHeight: CGFloat
    let font: NSFont
    let accentColor: Color
    let scheme: ColorScheme
    var onCommandReturn: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            focused: $focused,
            measuredHeight: $measuredHeight,
            minHeight: minHeight,
            maxHeight: maxHeight,
            onCommandReturn: onCommandReturn
        )
    }

    func makeNSView(context: Context) -> PanelTextScrollView {
        let scroll = PanelTextScrollView()
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets()

        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(containerSize: NSSize(width: 240, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)

        let tv = PanelTextNSTextView(frame: .zero, textContainer: container)
        tv.minSize = NSSize(width: 0, height: minHeight)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.allowsUndo = true
        tv.isRichText = false
        tv.importsGraphics = false
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.textContainerInset = NSSize(width: 2, height: 2)
        tv.delegate = context.coordinator

        applyStyling(to: tv, forceAttributes: true)
        tv.placeholder = placeholder
        tv.setAccessibilityPlaceholderValue(placeholder)
        tv.string = text
        applyStorageAttributes(to: tv)

        tv.onFocusChange = { [weak coordinator = context.coordinator] isFocused in
            DispatchQueue.main.async {
                guard let coordinator, coordinator.focused.wrappedValue != isFocused else { return }
                coordinator.focused.wrappedValue = isFocused
            }
        }
        tv.onMoveToWindow = { [weak coordinator = context.coordinator, weak tv, weak scroll] in
            guard let coordinator, let tv, let scroll else { return }
            coordinator.recalculateLayout(tv, in: scroll)
            if coordinator.focused.wrappedValue, scroll.window?.firstResponder !== tv {
                DispatchQueue.main.async {
                    guard coordinator.focused.wrappedValue,
                          let window = scroll.window,
                          window.firstResponder !== tv else { return }
                    window.makeFirstResponder(tv)
                }
            }
        }
        tv.onCommandReturn = { [weak coordinator = context.coordinator] in
            coordinator?.onCommandReturn?()
        }

        scroll.documentView = tv
        scroll.onLayout = { [weak coordinator = context.coordinator, weak tv, weak scroll] in
            guard let tv, let scroll else { return }
            coordinator?.recalculateLayout(tv, in: scroll)
        }
        return scroll
    }

    func updateNSView(_ scroll: PanelTextScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.text = $text
        coordinator.focused = $focused
        coordinator.measuredHeight = $measuredHeight
        coordinator.minHeight = minHeight
        coordinator.maxHeight = maxHeight
        coordinator.onCommandReturn = onCommandReturn

        guard let tv = scroll.documentView as? PanelTextNSTextView else { return }
        let styleChanged = coordinator.lastScheme != scheme
            || coordinator.lastFont != font
            || coordinator.lastAccent != accentColor
        if styleChanged {
            coordinator.lastScheme = scheme
            coordinator.lastFont = font
            coordinator.lastAccent = accentColor
        }
        applyStyling(to: tv, forceAttributes: styleChanged)

        if tv.placeholder != placeholder {
            tv.placeholder = placeholder
            tv.setAccessibilityPlaceholderValue(placeholder)
            tv.needsDisplay = true
        }

        if tv.string != text, !tv.hasMarkedText() {
            tv.string = text
            applyStorageAttributes(to: tv)
            tv.needsDisplay = true
            coordinator.recalculateLayout(tv, in: scroll)
        } else if styleChanged, !tv.hasMarkedText() {
            applyStorageAttributes(to: tv)
            tv.needsDisplay = true
            coordinator.recalculateLayout(tv, in: scroll)
        }

        if focused, scroll.window?.firstResponder !== tv {
            DispatchQueue.main.async {
                guard coordinator.focused.wrappedValue,
                      let window = scroll.window,
                      window.firstResponder !== tv else { return }
                window.makeFirstResponder(tv)
                let end = (tv.string as NSString).length
                tv.setSelectedRange(NSRange(location: end, length: 0))
            }
        }
    }

    private func paragraphStyle() -> NSMutableParagraphStyle {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 3
        return para
    }

    private func applyStyling(to tv: PanelTextNSTextView, forceAttributes: Bool) {
        let ink = NSColor(YYColor.t1)
        let placeholderInk = NSColor(YYColor.t3)
        let para = paragraphStyle()
        if tv.font != font { tv.font = font }
        tv.textColor = ink
        tv.placeholderColor = placeholderInk
        tv.insertionPointColor = NSColor(accentColor)
        tv.defaultParagraphStyle = para
        if forceAttributes || tv.string.isEmpty {
            tv.typingAttributes = [
                .font: font,
                .foregroundColor: ink,
                .paragraphStyle: para,
            ]
        }
    }

    private func applyStorageAttributes(to tv: PanelTextNSTextView) {
        guard let storage = tv.textStorage, storage.length > 0 else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(YYColor.t1),
            .paragraphStyle: paragraphStyle(),
        ]
        storage.addAttributes(attrs, range: NSRange(location: 0, length: storage.length))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var focused: Binding<Bool>
        var measuredHeight: Binding<CGFloat>
        var minHeight: CGFloat
        var maxHeight: CGFloat
        var onCommandReturn: (() -> Void)?
        var lastScheme: ColorScheme?
        var lastFont: NSFont?
        var lastAccent: Color?
        private var lastReportedHeight: CGFloat = 0

        init(
            text: Binding<String>,
            focused: Binding<Bool>,
            measuredHeight: Binding<CGFloat>,
            minHeight: CGFloat,
            maxHeight: CGFloat,
            onCommandReturn: (() -> Void)?
        ) {
            self.text = text
            self.focused = focused
            self.measuredHeight = measuredHeight
            self.minHeight = minHeight
            self.maxHeight = maxHeight
            self.onCommandReturn = onCommandReturn
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? PanelTextNSTextView else { return }
            let raw = tv.string
            if text.wrappedValue != raw {
                text.wrappedValue = raw
            }
            if raw.isEmpty, let font = tv.font {
                let para = (tv.defaultParagraphStyle?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                tv.typingAttributes = [
                    .font: font,
                    .foregroundColor: NSColor(YYColor.t1),
                    .paragraphStyle: para,
                ]
            }
            tv.needsDisplay = true
            if let scroll = tv.enclosingScrollView as? PanelTextScrollView {
                recalculateLayout(tv, in: scroll)
            }
        }

        func recalculateLayout(_ tv: NSTextView, in scroll: PanelTextScrollView) {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc)
            let extra = lm.extraLineFragmentRect
            let insetY = tv.textContainerInset.height
            let contentH = ceil(max(used.maxY, extra.maxY) + insetY * 2)
            let targetH = min(max(contentH, minHeight), maxHeight)

            let needsScroll = contentH > maxHeight + 1
            if scroll.hasVerticalScroller != needsScroll {
                scroll.hasVerticalScroller = needsScroll
            }
            if needsScroll {
                if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay }
                if !scroll.autohidesScrollers { scroll.autohidesScrollers = true }
            } else if scroll.contentView.bounds.origin.y != 0 {
                scroll.contentView.scroll(to: .zero)
                scroll.reflectScrolledClipView(scroll.contentView)
            }

            let minDocH = max(scroll.contentSize.height, targetH)
            let desiredDocH = max(contentH, minDocH)
            if abs(tv.frame.height - desiredDocH) > 0.5 {
                tv.frame.size.height = desiredDocH
            }

            guard abs(targetH - lastReportedHeight) > 0.5 else { return }
            lastReportedHeight = targetH
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if abs(self.measuredHeight.wrappedValue - targetH) > 0.5 {
                    self.measuredHeight.wrappedValue = targetH
                }
            }
        }
    }
}

private final class PanelTextScrollView: NSScrollView {
    var onLayout: (() -> Void)?
    private var lastSize: NSSize = .zero

    override func layout() {
        if super.scrollerStyle != .overlay {
            super.scrollerStyle = .overlay
        }
        super.layout()
        let targetWidth = contentSize.width
        let targetHeight = contentSize.height
        if let tv = documentView as? NSTextView, targetWidth > 0 {
            let insetX = tv.textContainerInset.width
            let desiredContainerWidth = max(1, targetWidth - insetX * 2)
            if abs(tv.frame.width - targetWidth) > 0.5 {
                tv.frame.size.width = targetWidth
            }
            if let tc = tv.textContainer, abs(tc.containerSize.width - desiredContainerWidth) > 0.5 {
                tc.containerSize = NSSize(width: desiredContainerWidth, height: CGFloat.greatestFiniteMagnitude)
            }
            if abs(tv.minSize.width - targetWidth) > 0.5 || abs(tv.minSize.height - targetHeight) > 0.5 {
                tv.minSize = NSSize(width: targetWidth, height: targetHeight)
                if tv.frame.height < targetHeight {
                    tv.frame.size.height = targetHeight
                }
            }
        }
        if abs(bounds.width - lastSize.width) > 0.5 || abs(bounds.height - lastSize.height) > 0.5 {
            lastSize = bounds.size
            onLayout?()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if hasVerticalScroller {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}

private final class PanelTextNSTextView: NSTextView {
    var placeholder = ""
    var placeholderColor: NSColor = .tertiaryLabelColor
    var onFocusChange: ((Bool) -> Void)?
    var onMoveToWindow: (() -> Void)?
    var onCommandReturn: (() -> Void)?

    private let placeholderStorage = NSTextStorage()
    private let placeholderLayout = NSLayoutManager()
    private let placeholderContainer = NSTextContainer()
    private var placeholderLayoutReady = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            onMoveToWindow?()
        }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        needsDisplay = true
    }

    override func unmarkText() {
        super.unmarkText()
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command),
           event.keyCode == 36 || event.keyCode == 76,
           !hasMarkedText(),
           let onCommandReturn {
            onCommandReturn()
            return
        }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        if string.isEmpty, !hasMarkedText(), !placeholder.isEmpty {
            drawPlaceholder()
        }
        super.draw(dirtyRect)
    }

    private func drawPlaceholder() {
        guard let container = textContainer else { return }
        if !placeholderLayoutReady {
            placeholderLayoutReady = true
            placeholderLayout.addTextContainer(placeholderContainer)
            placeholderStorage.addLayoutManager(placeholderLayout)
        }
        placeholderContainer.containerSize = NSSize(
            width: max(1, container.containerSize.width),
            height: CGFloat.greatestFiniteMagnitude
        )
        placeholderContainer.lineFragmentPadding = container.lineFragmentPadding
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 12.5),
            .foregroundColor: placeholderColor,
            .paragraphStyle: defaultParagraphStyle ?? NSParagraphStyle.default,
        ]
        placeholderStorage.setAttributedString(NSAttributedString(string: placeholder, attributes: attrs))
        let range = placeholderLayout.glyphRange(for: placeholderContainer)
        if range.length > 0 {
            placeholderLayout.drawGlyphs(forGlyphRange: range, at: textContainerOrigin)
        }
    }
}
#endif

/// Tries what was typed once it looks whole, a moment after the typing stops; a new keystroke
/// starts over. What it found goes up as ticks, then a green line, then `done`.
@MainActor @Observable
final class AutoConnect {
    struct Tick: Identifiable {
        let id = UUID()
        let title: String
        var detail: String?
    }
    struct Outcome {
        var ticks: [Tick]
        var banner: String
    }
    enum Phase {
        case idle
        case checking(String)
        case ok(Outcome)
        case failed(String)
    }

    private(set) var phase = Phase.idle
    /// What the last try threw, to tell which row is at fault.
    private(set) var error: Error?
    private var task: Task<Void, Never>?

    var failed: Bool { if case .failed = phase { true } else { false } }
    var busy: Bool { if case .checking = phase { true } else { false } }

    func start(_ checking: String, delay: Duration = .milliseconds(600),
               describe: @escaping (Error) -> String = { Library.message(for: $0) },
               work: @escaping @MainActor () async throws -> Outcome,
               done: @escaping @MainActor () -> Void) {
        task?.cancel()
        // Typing again: the last answer goes quickly, not in a blink.
        if case .idle = phase {} else { withAnimation(YYMotion.exit) { phase = .idle } }
        task = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            withAnimation(YYMotion.standard) { phase = .checking(checking) }
            do {
                let o = try await work()
                guard !Task.isCancelled else { return }
                withAnimation(YYMotion.standard) { phase = .ok(o) }
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled else { return }
                done()
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self.error = error
                withAnimation(YYMotion.standard) { phase = .failed(describe(error)) }
            }
        }
    }

    func reset() {
        task?.cancel()
        task = nil
        error = nil
        withAnimation(YYMotion.exit) { phase = .idle }
    }

    /// Long enough and in one piece: worth trying.
    static func looksLikeKey(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count >= 20 && !t.contains(where: \.isWhitespace)
    }

    /// http(s), with a host that could be reached: worth trying.
    static func looksLikeAddress(_ s: String) -> Bool {
        guard let u = URL(string: s.trimmingCharacters(in: .whitespaces)), let scheme = u.scheme, scheme.hasPrefix("http"),
              let host = u.host(), !host.isEmpty else { return false }
        return host.contains(".") || host == "localhost" || u.port != nil
    }
}

/// Under the fields: why it didn't work, in red; or the ticks and the green line.
struct AutoConnectStatus: View {
    let connect: AutoConnect

    var body: some View {
        switch connect.phase {
        case .idle:
            EmptyView()
        case .failed(let why):
            Text(why).font(.yy(size: PanelScale.k * 11)).lineSpacing(2).foregroundStyle(YYColor.danger)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.top, -4)
        case .checking(let what):
            card {
                HStack(spacing: 9) {
                    ProgressView().controlSize(.mini).frame(width: 15)
                    Text(what).font(.yy(size: PanelScale.k * 12)).foregroundStyle(YYColor.t3)
                }
            }
        case .ok(let o):
            card {
                ForEach(o.ticks) { t in
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "checkmark").font(.yy(size: PanelScale.k * 8, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 15, height: 15).background(YYColor.ok, in: .circle)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.title).font(.yy(size: PanelScale.k * 12)).foregroundStyle(YYColor.t1)
                            if let d = t.detail { Text(d).font(.yy(size: PanelScale.k * 11)).foregroundStyle(YYColor.t3) }
                        }
                    }
                }
                HStack(spacing: 7) {
                    Image(systemName: "checkmark").font(.yy(size: PanelScale.k * 10.5, weight: .bold))
                    Text(o.banner).font(.yy(size: PanelScale.k * 12, weight: .medium))
                }
                .foregroundStyle(YYColor.ok)
                .padding(.horizontal, 9).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(YYColor.ok.opacity(0.12), in: .rect(cornerRadius: 8))
                .padding(.top, 2)
            }
        }
    }

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7) { c() }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(YYColor.card, in: .rect(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(YYColor.line, lineWidth: 0.5))
            .transition(.opacity.combined(with: .offset(y: -3)))
    }
}
