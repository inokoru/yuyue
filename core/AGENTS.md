# Core (`core/yuyue-core` & `core/yuyue-cli`) Agent Guide

## Scope & Ownership
- Owns all cross-platform business rules: book parsing (EPUB/PDF/MOBI/TXT/MD/ZIP), GBK detection, sentence segmentation, Simplified/Traditional conversion, search, reading progress, shelf/collections/tags/stats, highlights/bookmarks/vocab/review, reader settings & custom paper math, HLC CRDT sync logs, `.yuyue` snapshots, drama cast/mixing, audiobook alignment, and update version/changelog parsing.
- **Core-First rule**: never duplicate business rules in Swift, Kotlin, or C#. Put shared logic here and expose a clean UniFFI surface.

## Hard Constraints
- **Typed errors only**: use `CoreError` variants (`Empty`, `TooLarge`, `PasswordProtected`, `PermissionDenied`, `OutOfSpace`, etc. in `core/yuyue-core/src/error.rs`). Never encode error categories in string messages.
- **C# UniFFI name collisions**: never export a UniFFI type named `TimeSpan` (collides with `System.TimeSpan` in C#; use `AudioSpan`) or other BCL clashes. Always run `node scripts/check-csharp-name-collisions.mjs`.
- **No process-random hashing for stable IDs/seeds**: use deterministic keys or FNV-1a / SHA-256.
- **Conformance coverage**: any new cross-platform core behavior gets a declarative scenario in `fixtures/conformance/` so Rust, Swift, Kotlin, and C# all verify identical output.
- **Backward compatibility**: never break existing libraries/snapshots in `fixtures/legacy/`.
- **UI copy & terminology**: follow `docs/copy-style.md` for any `crate::i18n::tr(...)` user-facing text and run `node scripts/check-copy.mjs --diff --list`.

## Verification Commands
```sh
cd core && cargo test --workspace --locked
cd core && cargo build -p yuyue-cli --locked
node scripts/check-error-kinds.mjs
node scripts/check-csharp-name-collisions.mjs
node scripts/sync-webdav-e2e.mjs
node scripts/sync-s3-e2e.mjs
```
