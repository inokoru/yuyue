# Android (`android/` — Kotlin + Jetpack Compose) Agent Guide

## Scope & Ownership
- Native Android app under `android/app/src/main/java/app/yuyue/` using Jetpack Compose, Material 3, Haze, and UniFFI JNA bindings (`yuyue-core`).

## Pitfalls & Rules
- **256 DEX register ceiling**: never let a single `@Composable` sheet/screen grow monolithic with dozens of local states/lambdas — `testDebugUnitTest` can pass while `assembleDebug` / R8 fails (`82c6b804`). Split complex sheets into smaller child composables.
- **E-ink & WebView**: avoid half-page tile flash on instant page turns (`36d1d5d3`) and ensure swipe paging recovers after lock/unlock (`70c61fed`).
- **Stable test IDs**: attach `Modifier.testTag("yy.*")` (paired with `semantics { testTagsAsResourceId = true }` at root when needed) on primary shelf, reader, and settings controls (see `e2e/AGENTS.md`).
- **Zero-emulator UI verification**:
  - Unit + UniFFI conformance tests run on JVM via `./gradlew testDebugUnitTest` (pass `-Djna.library.path="$PWD/../core/target/debug"`).
  - Compose Preview Screenshot tests (`android/app/src/screenshotTest/`) render real Compose screens on JVM via `layoutlib` — **no Android emulator required** (`./gradlew :app:validateDebugScreenshotTest` / `:app:updateDebugScreenshotTest`).
- **Localization & copy**: follow `docs/copy-style.md` (run `node scripts/check-copy.mjs --diff --list`), run `python3 scripts/l10n-android-missing.py`, and keep `extra-en.json` complete.

## Verification Commands
```sh
cd core && cargo build -p yuyue-core --lib --locked
cd ../android
./gradlew testDebugUnitTest assembleDebug --no-daemon -Djna.library.path="$PWD/../core/target/debug"
./gradlew :app:validateDebugScreenshotTest --no-daemon   # zero-emulator Compose UI screenshot check
python3 ../scripts/l10n-android-missing.py
```
