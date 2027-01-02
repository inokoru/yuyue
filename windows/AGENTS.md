# Windows (`windows/` — WinUI 3, C# 14, XAML) Agent Guide

## Scope & Ownership
- Unpackaged, self-contained WinUI 3 desktop app (`WindowsPackageType=None`, `WindowsAppSDKSelfContained=true`, `net10.0-windows10.0.22621.0`) under `windows/Yuyue/`, plus xUnit tests in `windows/Yuyue.Tests/`.

## Pitfalls & Rules (Especially When Editing from macOS)
- **Disambiguate C# types explicitly**: always write `System.TimeSpan` (never bare `TimeSpan` if UniFFI or WinRT namespaces are in scope) and `Microsoft.UI.Dispatching.DispatcherQueue` when ambiguous; avoid `CS0104` (`7138d2e0`, `ee189d50`).
- **Explicit `float` casts**: WinUI / Composition / Vector2 / Vector3 APIs take `float`, not `double`. Do not pass `double` expressions without `(float)` (`7138d2e0`).
- **Explicit `using` directives in `Yuyue.Tests`**: double-check `using System.Text;` etc. before pushing (`e8d6e08c`).
- **WebView2 virtual desktop guard**: never disable DWM cloaking visibility handling on WebView2 hosts (`d1c6b474`, `WebView2VirtualDesktopGuardTests.cs`).
- **Release vs Debug CLI flags**: `--library`, `--tab`, `--view`, `--settings`, and positional book paths work in Release; `--seed-demo`, `--open`, `--panel`, `--left-panel`, `--listen-bar`, `--settings-dialog`, `--dark`, `--light` are `#if DEBUG` only (`App.xaml.cs`). Theme/prefs in Release must be seeded via `windows-prefs.json`.
- **Stable test IDs**: set `AutomationProperties.AutomationId="yy.*"` on primary shelf, reader, and settings controls (see `e2e/AGENTS.md`).
- **Localization & copy audit**: follow `docs/copy-style.md` (run `node scripts/check-copy.mjs --diff --list`) and run `node windows/build-l10n.mjs --audit` whenever changing XAML or C# UI strings (works on macOS too!).

## Verification Commands
On macOS (pre-push static checks):
```sh
node scripts/check-csharp-name-collisions.mjs
node scripts/check-error-kinds.mjs
node windows/build-l10n.mjs --audit
```
On Windows / CI (`windows-latest`):
```powershell
./windows/build-core.ps1 -Arch x64 -SkipTokens
dotnet build windows/Yuyue/Yuyue.csproj -c Release -p:Platform=x64 --warnaserror:false
dotnet test windows/Yuyue.Tests/Yuyue.Tests.csproj -c Release -p:Platform=x64 --verbosity minimal
```
