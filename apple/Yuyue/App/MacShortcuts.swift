#if os(macOS)
import AppKit
import SwiftUI
import YuyueCore

/// Manages customizable macOS keyboard shortcuts backed by `yuyue-core`'s canonical shortcut engine
/// (`shortcuts.rs`). Stored per-device in `UserDefaults` so macOS and Windows keep platform-native
/// defaults independently.
@MainActor
@Observable
final class ShortcutStore {
    static let shared = ShortcutStore()
    static let storageKey = "shortcuts.overrides"

    enum AssignOutcome: Equatable {
        case saved
        case validationError(ShortcutValidationError)
        case conflict(ShortcutConflict)
    }

    private let defaults: UserDefaults
    private(set) var specs: [ShortcutSpec] = []
    private(set) var bindings: [ShortcutBinding] = []
    private(set) var overrides: [String: String] = [:]

    /// True while a shortcut recorder pill in Settings is actively capturing keystrokes,
    /// pausing window-level settings hotkeys (`↑`/`↓`/`⌘F`/`⌘K`/`⌘Z`).
    var isRecording = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        specs = shortcutCatalog(platform: .mac)
        reload()
    }

    var hasCustomBindings: Bool {
        bindings.contains(where: \.isCustom)
    }

    func reload() {
        let raw = defaults.string(forKey: Self.storageKey) ?? "{}"
        if let data = raw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            overrides = decoded
        } else {
            overrides = [:]
        }
        bindings = shortcutResolveBindings(overridesJson: encodedOverrides(), platform: .mac)
    }

    func binding(for actionID: String) -> ShortcutBinding? {
        bindings.first { $0.id == actionID }
    }

    func spec(for actionID: String) -> ShortcutSpec? {
        specs.first { $0.id == actionID }
    }

    func chord(for actionID: String) -> String {
        binding(for: actionID)?.chord ?? ""
    }

    func displayLabel(for actionID: String) -> String {
        let label = binding(for: actionID)?.displayLabel ?? ""
        return label.isEmpty ? "" : label
    }

    /// Converts an action's effective canonical chord into a SwiftUI `KeyboardShortcut` for menu
    /// bar items. Bare single-key bindings (like `space`, `left`, `right`) return `nil` here so
    /// typing in text fields never triggers menu commands; reader views handle them directly.
    func swiftUIShortcut(for actionID: String) -> KeyboardShortcut? {
        let raw = chord(for: actionID)
        guard !raw.isEmpty else { return nil }
        return Self.parseSwiftUIShortcut(raw)
    }

    static func parseSwiftUIShortcut(_ canonical: String) -> KeyboardShortcut? {
        let trimmed = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let tokens: [String]
        if trimmed == "+" {
            tokens = ["+"]
        } else if trimmed.hasSuffix("++") {
            let prefix = String(trimmed.dropLast(2))
            tokens = (prefix.isEmpty ? [] : prefix.split(separator: "+").map(String.init)) + ["+"]
        } else {
            tokens = trimmed.split(separator: "+").map(String.init)
        }
        guard let keyToken = tokens.last else { return nil }

        var mods: EventModifiers = []
        for mod in tokens.dropLast() {
            switch mod {
            case "Primary": mods.insert(.command)
            case "Ctrl": mods.insert(.control)
            case "Alt": mods.insert(.option)
            case "Shift": mods.insert(.shift)
            default: return nil
            }
        }

        // Never bind unmodified printable keys or arrows in the global menu bar (would hijack text input).
        let isFunctionKey = keyToken.hasPrefix("f") && Int(keyToken.dropFirst()).map { (1 ... 12).contains($0) } == true
        let hasCommandMod = mods.contains(.command) || mods.contains(.control) || mods.contains(.option)
        guard hasCommandMod || isFunctionKey else { return nil }

        guard let equivalent = keyEquivalent(for: keyToken) else { return nil }
        return KeyboardShortcut(equivalent, modifiers: mods)
    }

    private static func keyEquivalent(for token: String) -> KeyEquivalent? {
        switch token {
        case "space": return .space
        case "up": return .upArrow
        case "down": return .downArrow
        case "left": return .leftArrow
        case "right": return .rightArrow
        case "pageup": return .pageUp
        case "pagedown": return .pageDown
        case "home": return .home
        case "end": return .end
        case "return": return .return
        case "tab": return .tab
        default:
            if token.count == 1, let ch = token.first {
                return KeyEquivalent(ch)
            }
            if token.hasPrefix("f"), let n = Int(token.dropFirst()), (1 ... 12).contains(n),
               let scalar = UnicodeScalar(0xF704 + (n - 1)) {
                return KeyEquivalent(Character(scalar))
            }
            return nil
        }
    }

    /// Converts an `NSEvent` keyDown into our canonical chord syntax via `yuyue-core`.
    static func canonicalChord(from event: NSEvent) -> String? {
        guard let keyToken = keyToken(from: event) else { return nil }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        var parts: [String] = []
        if flags.contains(.command) { parts.append("Primary") }
        if flags.contains(.control) { parts.append("Ctrl") }
        if flags.contains(.option) { parts.append("Alt") }
        if flags.contains(.shift) { parts.append("Shift") }
        parts.append(keyToken)
        return shortcutNormalizeChord(raw: parts.joined(separator: "+"), platform: .mac)
    }

    private static func keyToken(from event: NSEvent) -> String? {
        switch event.keyCode {
        case 49: return "space"
        case 123: return "left"
        case 124: return "right"
        case 125: return "down"
        case 126: return "up"
        case 116: return "pageup"
        case 121: return "pagedown"
        case 115: return "home"
        case 119: return "end"
        case 36, 76: return "return"
        case 48: return "tab"
        case 24: return "+"
        case 27: return "-"
        case 33: return "["
        case 30: return "]"
        case 43: return ","
        case 47: return "."
        case 44: return "/"
        case 41: return ";"
        case 39: return "'"
        case 42: return "\\"
        case 50: return "`"
        case 122: return "f1"
        case 120: return "f2"
        case 99: return "f3"
        case 118: return "f4"
        case 96: return "f5"
        case 97: return "f6"
        case 98: return "f7"
        case 100: return "f8"
        case 101: return "f9"
        case 109: return "f10"
        case 103: return "f11"
        case 111: return "f12"
        default:
            guard let chars = event.charactersIgnoringModifiers?.lowercased(), chars.count == 1 else {
                return nil
            }
            return chars
        }
    }

    func matches(_ event: NSEvent, actionID: String) -> Bool {
        let target = chord(for: actionID)
        guard !target.isEmpty, let got = Self.canonicalChord(from: event) else { return false }
        return got == target
    }

    /// Validates, checks conflicts, and applies a new chord for `actionID`.
    @discardableResult
    func assign(actionID: String, rawChord: String, replaceConflict: Bool = false) -> AssignOutcome {
        guard let normalized = shortcutNormalizeChord(raw: rawChord, platform: .mac) else {
            return .validationError(.invalidFormat)
        }
        if let error = shortcutValidateChord(actionId: actionID, chord: normalized, platform: .mac) {
            return .validationError(error)
        }
        let json = encodedOverrides()
        if !normalized.isEmpty,
           let conflict = shortcutFindConflict(actionId: actionID, chord: normalized, overridesJson: json, platform: .mac) {
            if !replaceConflict {
                return .conflict(conflict)
            }
            // Clear the conflicting action before assigning to the target.
            overrides[conflict.actionId] = ""
        }

        let oldLabel = Self.displayOrUnset(binding(for: actionID)?.displayLabel ?? "")
        let defChord = spec(for: actionID)?.defaultChord ?? ""
        if normalized == defChord {
            overrides.removeValue(forKey: actionID)
        } else {
            overrides[actionID] = normalized
        }
        persist()
        let newLabel = Self.displayOrUnset(shortcutFormatChord(chord: normalized, platform: .mac))
        if oldLabel != newLabel {
            SettingsLog.shared.flash = .init(
                date: .now,
                title: Self.title(for: actionID),
                to: newLabel,
                from: oldLabel
            )
        }
        return .saved
    }

    func reset(actionID: String) {
        let oldLabel = Self.displayOrUnset(binding(for: actionID)?.displayLabel ?? "")
        overrides.removeValue(forKey: actionID)
        persist()
        let newLabel = Self.displayOrUnset(binding(for: actionID)?.displayLabel ?? "")
        if oldLabel != newLabel {
            SettingsLog.shared.flash = .init(
                date: .now,
                title: Self.title(for: actionID),
                to: newLabel,
                from: oldLabel
            )
        }
    }

    func resetAll() {
        guard !overrides.isEmpty else { return }
        overrides.removeAll()
        persist()
        SettingsLog.shared.flash = .init(
            date: .now,
            title: String(localized: "快捷键"),
            to: String(localized: "已恢复默认"),
            from: String(localized: "自定义")
        )
    }

    private func encodedOverrides() -> String {
        guard let data = try? JSONEncoder().encode(overrides),
              let str = String(data: data, encoding: .utf8) else { return "{}" }
        return str
    }

    private func persist() {
        let json = encodedOverrides()
        if overrides.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
        } else {
            defaults.set(json, forKey: Self.storageKey)
        }
        bindings = shortcutResolveBindings(overridesJson: json, platform: .mac)
    }

    static func displayOrUnset(_ formatted: String) -> String {
        formatted.isEmpty ? String(localized: "未设置") : formatted
    }

    static func validationMessage(for error: ShortcutValidationError) -> String {
        switch error {
        case .reservedSystem:
            String(localized: "该组合键为系统或编辑保留快捷键，无法占用")
        case .modifierRequired:
            String(localized: "该操作需搭配 ⌘、⌥、⌃ 或使用功能键（F1–F12）")
        case .invalidFormat:
            String(localized: "暂不支持此按键组合，请换一个快捷键")
        }
    }

    static func categoryTitle(for category: ShortcutCategory) -> String {
        switch category {
        case .navigation: String(localized: "翻页与导航")
        case .reading: String(localized: "阅读与搜索")
        case .listening: String(localized: "听书朗读")
        case .window: String(localized: "窗口与面板")
        }
    }

    static func title(for actionID: String) -> String {
        switch actionID {
        case "next_page": String(localized: "下一页")
        case "prev_page": String(localized: "上一页")
        case "next_chapter": String(localized: "下一章")
        case "prev_chapter": String(localized: "上一章")
        case "jump_progress": String(localized: "跳到进度")
        case "book_search": String(localized: "书内搜索")
        case "search_next": String(localized: "搜索下一处")
        case "search_prev": String(localized: "搜索上一处")
        case "toggle_bookmark": String(localized: "加书签 / 取消书签")
        case "font_increase": String(localized: "字号大一号")
        case "font_decrease": String(localized: "字号小一号")
        case "toggle_translate": String(localized: "译文对照")
        case "toggle_play": String(localized: "朗读 / 暂停")
        case "prev_sentence": String(localized: "上一句")
        case "next_sentence": String(localized: "下一句")
        case "replay_sentence": String(localized: "重播当前句")
        case "quick_search": String(localized: "搜索 / 问书伴")
        case "toggle_toc": String(localized: "目录")
        case "toggle_sidebar": String(localized: "显示或收起侧栏")
        case "toggle_companion": String(localized: "书伴")
        case "toggle_immersive": String(localized: "沉浸阅读")
        default: actionID
        }
    }
}

/// Applies the live customizable `KeyboardShortcut` for `actionID` when bound to a menu-safe chord.
struct DynamicShortcutModifier: ViewModifier {
    let actionID: String
    private var store: ShortcutStore { .shared }

    @ViewBuilder
    func body(content: Content) -> some View {
        if let shortcut = store.swiftUIShortcut(for: actionID) {
            content.keyboardShortcut(shortcut)
        } else {
            content
        }
    }
}

extension View {
    func yyShortcut(_ actionID: String) -> some View {
        modifier(DynamicShortcutModifier(actionID: actionID))
    }
}

// MARK: - Settings · 快捷键

/// 设置 · 快捷键: click any keycap pill to record a new shortcut live, with conflict resolution
/// and one-click reset to defaults.
struct MacShortcutsSettings: View {
    private var store: ShortcutStore { .shared }
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @State private var recordingID: String?
    @State private var notice: String?
    @State private var pendingConflict: (actionID: String, chord: String, conflict: ShortcutConflict)?

    private var tint: YYTint { YYTint.resolve(tintID) }

    private let categories: [ShortcutCategory] = [.navigation, .reading, .listening, .window]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let pending = pendingConflict {
                conflictBanner(pending)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else if let notice {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.yy(size: 12))
                        .foregroundStyle(YYColor.danger)
                    Text(notice)
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t1)
                    Spacer(minLength: 0)
                    Button("知道了") { self.notice = nil }
                        .font(.yy(size: 11.5, weight: .medium))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(YYColor.card, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(YYColor.danger.opacity(0.35), lineWidth: 1))
                .transition(.opacity)
            }

            ForEach(categories, id: \.self) { category in
                let items = store.specs.filter { $0.category == category }
                if !items.isEmpty {
                    SettingsHeading(ShortcutStore.categoryTitle(for: category))
                    SettingsCard {
                        ForEach(items, id: \.id) { spec in
                            shortcutRow(spec)
                        }
                    }
                }
            }

            HStack(spacing: 12) {
                Label("点击右侧键帽直接按键录制；按 Esc 取消，按 Delete 清除绑定。", systemImage: "keyboard")
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.t3)
                Spacer(minLength: 8)
                Button("恢复全部默认") {
                    stopRecording()
                    pendingConflict = nil
                    notice = nil
                    store.resetAll()
                }
                .buttonStyle(YYButtonStyle(kind: .plain, size: .small))
                .disabled(!store.hasCustomBindings)
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)
        }
        .settingsAnchor(.shortcutsCustomize, card: false)
        .animation(YYMotion.standard, value: pendingConflict?.actionID)
        .animation(YYMotion.standard, value: notice)
        .background(
            ShortcutKeyCaptureHost(
                isActive: recordingID != nil,
                onKey: handleCapturedEvent
            )
        )
        .onDisappear {
            stopRecording()
        }
    }

    private func shortcutRow(_ spec: ShortcutSpec) -> some View {
        let binding = store.binding(for: spec.id)
        let isRecording = recordingID == spec.id
        let isCustom = binding?.isCustom == true
        let label = binding?.displayLabel ?? ""

        return SettingsRow(
            ShortcutStore.title(for: spec.id),
            detail: isCustom ? String(localized: "已自定义") : nil,
            compact: true
        ) {
            HStack(spacing: 8) {
                if isCustom && !isRecording {
                    Button {
                        pendingConflict = nil
                        notice = nil
                        store.reset(actionID: spec.id)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.yy(size: 11, weight: .medium))
                            .foregroundStyle(YYColor.t3)
                            .frame(width: 24, height: 24)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "恢复默认快捷键"))
                }

                Button {
                    if isRecording {
                        stopRecording()
                    } else {
                        pendingConflict = nil
                        notice = nil
                        recordingID = spec.id
                        store.isRecording = true
                    }
                } label: {
                    Text(
                        isRecording
                            ? String(localized: "按下快捷键…")
                            : (label.isEmpty ? String(localized: "未设置") : label)
                    )
                    .font(.yy(size: 11.5, weight: isRecording || !label.isEmpty ? .medium : .regular))
                    .monospacedDigit()
                    .foregroundStyle(
                        isRecording ? tint.accent
                            : (label.isEmpty ? YYColor.t3 : YYColor.t1)
                    )
                    .padding(.horizontal, 10)
                    .frame(minWidth: 82, minHeight: 26)
                    .background(
                        isRecording ? tint.accent.opacity(0.12) : YYColor.inset,
                        in: .rect(cornerRadius: 7)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(
                                isRecording ? tint.accent : YYColor.line,
                                lineWidth: isRecording ? 1.5 : 0.75
                            )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("yy.shortcut.\(spec.id)")
            }
        }
    }

    private func conflictBanner(_ pending: (actionID: String, chord: String, conflict: ShortcutConflict)) -> some View {
        let keyLabel = shortcutFormatChord(chord: pending.chord, platform: .mac)
        let holder = ShortcutStore.title(for: pending.conflict.actionId)
        let target = ShortcutStore.title(for: pending.actionID)
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.yy(size: 12.5))
                .foregroundStyle(YYColor.danger)
            Text(String(localized: "「\(keyLabel)」已被「\(holder)」占用，是否改为分配给「\(target)」？"))
                .font(.yy(size: 11.5))
                .foregroundStyle(YYColor.t1)
            Spacer(minLength: 6)
            Button("取消") {
                pendingConflict = nil
            }
            .buttonStyle(YYButtonStyle(kind: .plain, size: .small))
            Button("替换") {
                _ = store.assign(actionID: pending.actionID, rawChord: pending.chord, replaceConflict: true)
                pendingConflict = nil
                notice = nil
            }
            .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(YYColor.card, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(YYColor.danger.opacity(0.4), lineWidth: 1))
    }

    private func stopRecording() {
        recordingID = nil
        store.isRecording = false
    }

    private func handleCapturedEvent(_ event: NSEvent) -> Bool {
        guard let targetID = recordingID else { return false }
        // Esc cancels recording without modifying the current binding.
        if event.keyCode == 53 {
            stopRecording()
            return true
        }
        // Delete / Forward Delete with no modifiers clears the binding.
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty && (event.keyCode == 51 || event.keyCode == 117) {
            stopRecording()
            pendingConflict = nil
            notice = nil
            _ = store.assign(actionID: targetID, rawChord: "")
            return true
        }
        guard let chord = ShortcutStore.canonicalChord(from: event) else {
            notice = ShortcutStore.validationMessage(for: .invalidFormat)
            return true
        }
        stopRecording()
        switch store.assign(actionID: targetID, rawChord: chord, replaceConflict: false) {
        case .saved:
            notice = nil
            pendingConflict = nil
        case .validationError(let err):
            pendingConflict = nil
            notice = ShortcutStore.validationMessage(for: err)
        case .conflict(let conflict):
            notice = nil
            pendingConflict = (targetID, chord, conflict)
        }
        return true
    }
}

/// Captures `NSEvent` keyDown events locally while a shortcut pill is in recording state.
private struct ShortcutKeyCaptureHost: NSViewRepresentable {
    var isActive: Bool
    var onKey: (NSEvent) -> Bool

    final class Host: NSView {
        var isActive = false
        var onKey: ((NSEvent) -> Bool)?
        nonisolated(unsafe) private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            monitor.map(NSEvent.removeMonitor)
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, self.isActive, let win = self.window, event.window === win else {
                        return false
                    }
                    return self.onKey?(event) ?? false
                }
                return handled ? nil : event
            }
        }

        deinit {
            monitor.map(NSEvent.removeMonitor)
        }
    }

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.isActive = isActive
        host.onKey = onKey
        return host
    }

    func updateNSView(_ host: Host, context: Context) {
        host.isActive = isActive
        host.onKey = onKey
    }
}
#endif
