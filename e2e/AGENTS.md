# E2E (`e2e/`) Agent Guide

## Architecture & Strategy
- Powered by `e2e-inc/e2e` (`@e2e-dev/web`, `@e2e-dev/desktop`, `@e2e-dev/mobile`, plus temporary Windows UIA engine `engines/windows-desktop.ts` until upstream `@e2e-dev/desktop-win32-x64` ships in `0.27`).
- **Deterministic-first rule**: prefer zero-LLM `screen.getByTestId('yy.*')` / `screen.getByRole(...)` / `browser.frameLocator('#frame')` + real disk/`yuyue-cli` state checks over VLM `agent.assert(..., { vision: true })`. Reserve VLM assertions strictly for subjective visual polish (contrast, clipping, typography aesthetics).

## Canonical Cross-Platform Test IDs (`yy.*`)
Keep these IDs aligned across Apple (`.accessibilityIdentifier`), Android (`Modifier.testTag`), and Windows (`AutomationProperties.AutomationId`):
- Shelf: `yy.shelf.import`, `yy.shelf.settings`, `yy.shelf.search`
- Reader: `yy.reader.listen`, `yy.reader.toc`, `yy.reader.search`, `yy.reader.typeset`, `yy.reader.companion`, `yy.reader.notes`, `yy.reader.more`

## Hard Rules for Writing E2E Tests
1. **No wrapper-only assertions**: Web reader tests must inspect `#frame` DOM (`data-yy-paper`, `--yy-fs`, `--yy-cols`, `data-yy-reading`, `.yy-ink`), not only demo panel buttons.
2. **No OR-branch soft passes**: never write `"看到正文或书架"` for persistence or `"书架为空或弹出提示"` for error handling. Assert the exact contract.
3. **Graceful close for persistence**: on Windows, close cleanly (`WM_CLOSE`) so `OnClosing` state persists; never claim persistence after a forced kill without turning pages or modifying state.
4. **macOS isolation safety**: never run against Release `Yuyue.app` or touch the real library/Keychain. Always require a Debug build, `-debugNoKeychain 1`, and container-isolated `-debugLibrary ~/...` (or an unsandboxed scratch copy).
5. **Keep prompts in sync with UI**: when renaming controls or changing defaults (e.g. highlight style, floating vs docked listen bar, sidebar button location), update `e2e/tests/` in the same change.
6. **Minimize fixed `pause()`**: prefer `expect(...).toBeVisible()` / `toHaveAttribute()` / `agent.waitFor(...)`.

## Verification Commands
```sh
node e2e/scripts/validate-suite.mjs
pnpm --dir e2e run typecheck
pnpm --dir e2e run run:web          # zero-LLM, runs locally & in CI
```
