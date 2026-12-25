#if os(macOS)
import Foundation
import Testing
import YuyueCore
@testable import Yuyue

@MainActor
struct ShortcutSettingsTests {
    @Test func `Core shortcut catalog, validation, formatting, and conflict engine work on macOS`() {
        let catalog = shortcutCatalog(platform: .mac)
        #expect(catalog.count >= 20)
        #expect(catalog.contains { $0.id == "next_page" && $0.defaultChord == "right" })
        #expect(catalog.contains { $0.id == "quick_search" && $0.defaultChord == "Primary+k" })

        #expect(shortcutNormalizeChord(raw: "cmd+opt+t", platform: .mac) == "Primary+Alt+t")
        #expect(shortcutFormatChord(chord: "Primary+Alt+t", platform: .mac) == "⌥⌘T")
        #expect(shortcutFormatChord(chord: "Primary+Ctrl+f", platform: .mac) == "⌃⌘F")

        #expect(shortcutValidateChord(actionId: "book_search", chord: "Primary+c", platform: .mac) == .reservedSystem)
        #expect(shortcutValidateChord(actionId: "book_search", chord: "j", platform: .mac) == .modifierRequired)
        #expect(shortcutValidateChord(actionId: "next_page", chord: "j", platform: .mac) == nil)
    }

    @Test func `ShortcutStore persists overrides, resolves conflicts, builds SwiftUI shortcuts, and resets`() {
        let suiteName = "yuyue.test.shortcuts.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ShortcutStore(defaults: defaults)
        #expect(!store.hasCustomBindings)
        #expect(store.chord(for: "toggle_companion") == "Primary+j")
        #expect(store.swiftUIShortcut(for: "toggle_companion") != nil)
        #expect(store.swiftUIShortcut(for: "next_page") == nil) // bare plain key stays out of global menu bar

        // Reserved key rejected
        #expect(store.assign(actionID: "toggle_companion", rawChord: "Primary+q") == .validationError(.reservedSystem))

        // Valid custom binding saved
        #expect(store.assign(actionID: "toggle_translate", rawChord: "Primary+Alt+l") == .saved)
        #expect(store.hasCustomBindings)
        #expect(store.chord(for: "toggle_translate") == "Primary+Alt+l")
        #expect(store.swiftUIShortcut(for: "toggle_translate") != nil)

        // Assigning duplicate triggers conflict until replaceConflict is true
        let conflictOutcome = store.assign(actionID: "replay_sentence", rawChord: "Primary+Alt+l")
        #expect(conflictOutcome == .conflict(ShortcutConflict(actionId: "toggle_translate", chord: "Primary+Alt+l")))
        #expect(store.assign(actionID: "replay_sentence", rawChord: "Primary+Alt+l", replaceConflict: true) == .saved)
        #expect(store.chord(for: "toggle_translate") == "")
        #expect(store.chord(for: "replay_sentence") == "Primary+Alt+l")

        // Reload from UserDefaults preserves overrides
        let reloaded = ShortcutStore(defaults: defaults)
        #expect(reloaded.chord(for: "replay_sentence") == "Primary+Alt+l")
        #expect(reloaded.chord(for: "toggle_translate") == "")

        // Reset restores defaults
        reloaded.resetAll()
        #expect(!reloaded.hasCustomBindings)
        #expect(reloaded.chord(for: "replay_sentence") == "")
        #expect(reloaded.chord(for: "toggle_companion") == "Primary+j")
    }
}
#endif
