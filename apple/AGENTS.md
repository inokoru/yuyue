# Apple (`apple/` — macOS 14+ & iOS 17+) Agent Guide

## Scope & Ownership
- One XcodeGen project (`apple/project.yml`) building both **macOS** (`Mac*` + shared views) and **iOS** (`apple/Yuyue/Phone/` + shared views).
- Uses Swift 6.0 with `SWIFT_DEFAULT_ACTOR_ISOLATION: MainActor` and `SWIFT_APPROACHABLE_CONCURRENCY: YES` on the app target (`nonisolated` on `YuyueSnapshotTests`).

## Pitfalls & Rules
- **Isolate `#if os(macOS)` / `#if os(iOS)` cleanly**: verify both targets build; do not let macOS-only menu/window logic leak into iOS or trigger heavy Metal/ASR setup eagerly on iOS (`07085ad0`).
- **State before notification**: clear/update pending state *before* posting synchronous `NotificationCenter` events to avoid re-entrant stack overflows (`37a79550`).
- **iOS file pickers**: always use `yyFilePicker` / `yyFolderPicker` (`DocumentPicker.swift`, UIKit `UIDocumentPickerViewController` with `asCopy: true`), never raw SwiftUI `.fileImporter` (`139eceb9`).
- **App Sandbox & Keychain in debug/E2E**:
  - `-debugLibrary <dir>` is `#if DEBUG` only (`App/Library.swift`). Use container-relative `~/...` paths or an unsandboxed scratch copy (`scripts/window-catalog.sh`), never external `/var/folders/...` on a sandboxed build.
  - Always pass `-debugNoKeychain 1` in automated/scratch runs so Settings → Companion/Listening does not hang on Keychain ACL modals.
- **Stable test IDs**: preserve and expand `.accessibilityIdentifier("yy.*")` on primary shelf, reader, and settings controls (see `e2e/AGENTS.md`).
- **Localization & copy**: follow `docs/copy-style.md` (run `node scripts/check-copy.mjs --diff --list`) and ensure every new Chinese UI string has an English entry in `apple/Yuyue/Localizable.xcstrings`.

## Verification Commands
```sh
cd apple && xcodegen
# Build macOS & iOS
xcodebuild -project Yuyue.xcodeproj -scheme Yuyue -configuration Debug \
  -destination 'generic/platform=macOS' -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Yuyue.xcodeproj -scheme Yuyue -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath build/dd-ios CODE_SIGNING_ALLOWED=NO build
# Run all non-snapshot behavioral/contract tests on macOS
xcodebuild test -project Yuyue.xcodeproj -scheme Yuyue -destination 'platform=macOS' \
  -derivedDataPath build/dd -skip-testing:YuyueSnapshotTests/ScreenCatalogTests CODE_SIGNING_ALLOWED=NO
# Check Apple English localization
python3 ../scripts/l10n-apple.py
```
