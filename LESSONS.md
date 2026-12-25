<!-- reviewed-through: 8728c116 (2026-12-21 15:05 +0800) -->
# Lessons from merged work

Yuyue spans Rust (`core/`), TypeScript WebView (`reader/`), Apple SwiftUI/AppKit/UIKit (`apple/`), Android Compose (`android/`), and Windows WinUI 3 (`windows/`), developed heavily with coding agents.

**Read this before changing code.** Each entry records what merged work or tests got wrong, why, the real commit/audit evidence, and the rule that would have caught it.

- **"Seen" counts distinct days or review rounds** where the same class of mistake appeared.
- **Promotion rule**: a lesson seen **3+ times** (or causing repeated multi-platform rework) moves into [AGENTS.md](AGENTS.md) and, wherever possible, becomes a deterministic script gate in `scripts/check-*.mjs` or CI.

---

## Cross-platform & Build Hygiene

**Disambiguate C# types and verify Windows-only compilation idioms before pushing from macOS.**
- Because Windows WinUI 3 cannot compile on macOS, missing `using` directives, `double`-to-`float` narrowing casts, and ambiguous type names (`TimeSpan`, `DispatcherQueue`) slip past local checks and only surface 10+ minutes later on `windows-latest` CI.
- Evidence: `7138d2e0` (CS0104 and `double`-to-`float` compile errors), `ee189d50` (`TimeSpan` and `DispatcherQueue` ambiguity in `WebSearchUI`), `e8d6e08c` (missing `using System.Text;` in `CohereAndOfflineVoiceTests`).
- When editing `windows/` from macOS: explicitly qualify `System.TimeSpan` / `Microsoft.UI.Dispatching.DispatcherQueue`, add explicit `(float)` casts on WinUI/Composition calls, run `node scripts/check-csharp-name-collisions.mjs` and `node windows/build-l10n.mjs --audit`, and never assume C# compiled until CI `windows` passes.
- Seen 3× (2026-12-13, 2026-12-14, 2026-12-17) — `TimeSpan` collision promoted to [check-csharp-name-collisions.mjs](scripts/check-csharp-name-collisions.mjs); keep watching general C# compile regressions.

**Keep large Jetpack Compose screens split so ART/R8 never exceeds 256 DEX registers.**
- Monolithic `@Composable` functions with dozens of local states/lambdas compile cleanly in Kotlin unit tests (`testDebugUnitTest`) and fail only during `assembleDebug` / R8 DEX generation.
- Evidence: `82c6b804` (`ShadowingPracticeSheet` exceeded 256 DEX registers).
- Split complex sheets/dialogs into focused child `@Composable` functions and run `./gradlew assembleDebug` (or verify Android CI) after major Compose additions.
- Seen 1× (2026-12-14).

**Keep macOS and iOS platform branches isolated — do not let shared Apple files leak iOS/macOS assumptions.**
- `apple/Yuyue/` compiles for both macOS 14+ and iOS 17+. Touching a shared Swift view, voice tab, or Metal/ASR init path often breaks the sibling Apple target or initializes heavy compute eagerly on iOS.
- Evidence: `41a731a6` (macOS dropdown menus & isolating voice tabs from iOS), `07085ad0` (iOS ASR setup triggered eagerly + podcast speech cancellation on exit), `5a275ccc` (iOS sheets & build errors).
- Check `#if os(macOS)` / `#if os(iOS)` boundaries and verify both macOS and iOS builds before finishing Apple changes.
- Seen 3× (2026-12-14, 2026-12-17, 2026-12-19) — promoted to [apple/AGENTS.md](apple/AGENTS.md).

---

## Core, State & Platform Lifecycle

**Clear or update state before synchronously notifying observers or posting notifications.**
- Posting a notification while pending state is still populated lets a synchronous observer re-enter the same path and overflow the stack.
- Evidence: `37a79550` (`KokoroDownload.applyPendingVoices()` posted `Player.voicePreferenceChanged` before clearing `pendingVoice`, causing synchronous recursion into `AVAudioPlayerNode.stop()` and `___chkstk_darwin` stack overflow).
- Snapshot and clear pending state *before* emitting notifications, and emit once per batch.
- Seen 1× (2026-12-11).

**On iOS, use UIKit `UIDocumentPickerViewController` (`asCopy: true`) with strong delegate retention instead of SwiftUI `.fileImporter`.**
- SwiftUI `.fileImporter` silently drops or fails under sheet transitions and loses security-scoped URL access on iOS; external reads must go through `NSFileCoordinator` and surface errors visibly.
- Evidence: `139eceb9` (replaced all iOS `.fileImporter` call sites with `DocumentPicker.swift` + `DocumentPickerTests`).
- Reuse `yyFilePicker` / `yyFolderPicker` (`DocumentPicker.swift`); never reintroduce raw `.fileImporter` on iOS.
- Seen 1× (2026-12-11).

**Hide WinUI 3 `WebView2` hosts when the window is cloaked on another Windows virtual desktop.**
- Uncloaked WebView2 child HWNDs bleed through across Windows 11 virtual desktops if visibility is not synced with DWM cloaking state.
- Evidence: `d1c6b474` (#187, covered by `WebView2VirtualDesktopGuardTests.cs`).
- Seen 1× (2026-12-17).

**A change to a shared reader/UI feature must update every sibling label, test, and E2E prompt in the same change.**
- Renaming controls or changing defaults without grepping `e2e/` and tests leaves stale tests that silently contradict the live app.
- Evidence (2026-12-21 E2E audit):
  - `换个样子` renamed to `更改样式` and `改想法` renamed to `编辑想法` (Mac/iOS/Windows), while `e2e/tests/03-highlight-thought-and-export.e2e.ts` still prompted the old names.
  - Default `ReadHighlightStyle` changed to `Text` (文字变色), while `e2e/tests/04-tts-listen-and-sleep.e2e.ts` still asserted `墨线高亮`.
  - Windows `LeftPaneBtn` moved to titlebar `SidebarToggleBtn`, and `ReaderBottomBarMode` defaulted to `"floating"` with a `"clock"` timer icon, while `e2e/tests/windows/02` and `05` still described the old layout.
- Whenever renaming a user-visible control or flipping a default setting, grep `e2e/tests/` and native test suites and update them together.
- Seen 2× (2026-12-16, 2026-12-21).

---

## Testing, E2E & Verification

**A test named for a guarantee must actually verify the target surface — never only a wrapper button or an OR-fallback.**
- Assertions that check only a demo wrapper control or pass on `"A or B"` stay green when the real feature is broken.
- Evidence (2026-12-21 E2E audit):
  - `e2e/tests/08-web-reader-smoke.e2e.ts` only checked `#panel` button `aria-pressed` and `#play` text without inspecting `#frame` DOM (`data-yy-paper`, `--yy-fs`, `--yy-cols`, `.yy-ink`).
  - `e2e/tests/02-reading-and-typography.e2e.ts` claimed `reading.progress_persistence` without restarting the app; `e2e/tests/windows/04-settings-and-persistence.e2e.ts` killed the app with `taskkill /F` without turning a page and accepted `"正文界面或书架中的《背影》"`.
  - `e2e/tests/windows/03-import-and-edge-cases.e2e.ts` accepted `"书架仍为空状态或给出友好提示"`, passing even if broken-file errors disappeared silently.
- Assert the real rendered/persisted effect (iframe DOM, post-graceful-close relaunch page, SQLite/CLI state, exported file bytes).
- Seen 2× (2026-12-16, 2026-12-21).

**Never let macOS E2E / debug scripts touch the real library or Keychain.**
- `-debugLibrary` is compiled only under `#if DEBUG` (`apple/Yuyue/App/Library.swift`), App Sandbox (`Yuyue.entitlements`) blocks writes to external `/var/folders/...` paths, and opening Settings → Companion/Listening without `-debugNoKeychain 1` hangs the main thread on Keychain ACL dialogs (`scripts/window-catalog.sh`).
- Evidence (2026-12-21 E2E audit): `e2e/.env.example` uncommented `YUYUE_BUILD=release` (affecting macOS too), `e2e/scripts/run-e2e.mjs` passed `os.tmpdir()` to a sandboxed Debug `.app`, and `e2e/e2e.config.ts` omitted `-debugNoKeychain 1`.
- Separate `YUYUE_WIN_BUILD` from `YUYUE_MAC_BUILD`, refuse Release/system-installed `.app` for macOS E2E, always pass `-debugNoKeychain 1`, and place `-debugLibrary` inside the app container (`~/yuyue-e2e-...`) or use an unsandboxed scratch copy.
- Seen 2× (2026-11-22 in `window-catalog.sh`, 2026-12-21 in `e2e/`).

**Do not count unexecuted VLM E2E specs as native CI proof.**
- `scripts/check-parity.mjs` previously counted every `e2e:` reference in `docs/parity.yaml` toward `nativeEvidenced`, even though CI only ran a regex header check (`validate-suite.mjs`) and never executed native `e2e/` specs.
- Distinguish deterministic/CI-executed evidence from manual/VLM-only E2E specs, and wire every deterministic suite (`e2e` typecheck + `run:web`, full Apple non-snapshot XCTests, Android unit + Compose screenshot validation) into `.github/workflows/ci.yml`.
- Seen 1× (2026-12-21).

**Gracefully close desktop apps before asserting persistence or scanning logs.**
- Hard-killing `Yuyue.exe` with `taskkill /F` skips `MainWindow` close persistence (`LastOpenTabs`) and truncating crash log inspection to 1200 chars misses earlier fatal lines as well as `[READER_INIT]` and `[MIGRATION_ERROR]`.
- Send `WM_CLOSE` first (falling back to `taskkill /F` only on timeout) and scan the full `yuyue.log`.
- Seen 1× (2026-12-21).

---

## Moved to `AGENTS.md` / Automated Gates

Lessons that already graduated into permanent rules and CI blockers:

| Lesson | Permanent enforcement |
|---|---|
| Classifying failures by localized message substrings (`d2e27c9e`, #151) | `CoreError` typed variants + `node scripts/check-error-kinds.mjs` |
| UniFFI type named `TimeSpan` colliding with `System.TimeSpan` in C# (`ad95f95d`, #186) | Use `AudioSpan` + `node scripts/check-csharp-name-collisions.mjs` |
| Shared Core/Reader API added without wiring all 4 native shells (`be29d80c`) | `node scripts/audit-api-parity.mjs` + `node scripts/check-platform-diff.mjs` |
| Bridge message schema drifting from TypeScript definitions (`c2d93922`) | `node reader/scripts/generate-schema.mjs --check` + 3-platform `ReaderBridgeContractTest*` |
| AI-written UI copy drifting into colloquialisms, forced metaphors, marketing hype, jargon, or curved quotes (`451cf3db`, `718ad7a2`, `d6e0ec53`, `8e167019`, `5e416249`, `aa7c631e`) | [docs/copy-style.md](docs/copy-style.md) + `node scripts/check-copy.mjs` (baseline-locked in CI) + `--diff --list` copy review table |
| Missing English localization keys on Apple / Android / Windows | `scripts/l10n-apple.py`, `scripts/l10n-android-missing.py`, `windows/build-l10n.mjs --audit` |
