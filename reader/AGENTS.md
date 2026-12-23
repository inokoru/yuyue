# Reader (`reader/`) Agent Guide

## Scope & Ownership
- Shared TypeScript/CSS WebView reader engine bundled into `reader/dist/` and hosted inside:
  - Apple `WKWebView` (WebKit)
  - Android System WebView (Chromium)
  - Windows `WebView2` (Chromium)
- Owns pagination/scroll geometry, punctuation compression, read-aloud highlight/ink (`data-yy-reading`, `.yy-ink`), highlights/search/color rules, dialogue bubbles, foreign word tap & interlinear gloss, and continuous chapter seams.

## Hard Constraints
- **Bridge schema is the contract**: whenever changing any JS ↔ Native message in `reader/src/bridge.ts`, `settings.ts`, `marks.ts`, or `foreign.ts`, run `pnpm schema` to regenerate `reader/schema/bridge-messages.schema.json` and update all three native `ReaderBridgeContractTest*` suites.
- **Dual-engine parity**: every layout/selection/bridge behavior must pass on **both WebKit and Chromium** in Playwright (`reader/test/*.spec.ts`).
- **Rebuild dist**: native apps bundle `reader/dist/`. Run `pnpm build` after any `reader/src/` change.

## Verification Commands
```sh
cd reader
pnpm schema:check
pnpm typecheck
pnpm build
pnpm test
```
And if demo/reader chrome changed, also run the zero-LLM Web E2E check:
```sh
pnpm --dir e2e run run:web
```
