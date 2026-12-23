# 语阅 · 全端端到端验收套件（基于 e2e-inc/e2e，Layer 4）

一套统一 TypeScript 端到端测试套件（`tests/**/*.e2e.ts`），基于开源框架 [**e2e**](https://github.com/e2e-inc/e2e)（`e2e` + `@e2e-dev/web` + `@e2e-dev/mobile` + `@e2e-dev/desktop` + 自定义 Windows UIA 驱动）统一覆盖 **Windows / macOS / Android / iOS / Web 五端**，直接对应 [docs/dev/testing.md](../docs/dev/testing.md) 与 [docs/parity.yaml](../docs/parity.yaml)。

相比原先拆分的 `e2e/midscene/` + `tests/midscene/` 两套配置，迁移到 `e2e` 后实现了：
- **一套框架、一套配置、一份报告**：跨端 Layer 4 主线（8 个文件）与 Windows 正式版视觉验收（6 个文件、18 条用例）统一在 `e2e/` 下管理，输出单页交互式 HTML 报告（`.e2e/report.html`）与 JUnit XML（`.e2e/junit.xml`）。
- **确定性定位器 + 自然语言 Agent 混写**：能用无障碍定位器 `screen.getByRole()` / `expect()` 校验的步骤零模型费用、毫秒级执行；复杂视觉/跨端流程用 `agent.act()` + `agent.assert(..., { vision: true })`。
- **动作回放缓存（Replay Cache）**：经过后续断言验证通过的 `agent.act()` 自动录制到 `.e2e/cache/`，复测与 CI（`--strict-cache`）可零模型调用重放。
- **开箱即用 MCP 实时调试**：`pnpm run mcp` 启动 `e2e mcp`，让 Claude Code / Codex / Cursor 等编程助手直接看屏、操作应用并生成测试代码。

## 五端驱动与支持总览

| 平台 | e2e 引擎 | 运行主机要求 | 隔离与准备能力 | 一键命令 |
|---|---|---|---|---|
| **Web 书页** | `@e2e-dev/web`（Playwright Chromium） | Windows / macOS / Linux | `app.command` 自动拉起 `reader/scripts/serve.mjs`（自动分配空闲端口），全确定性断言零模型开销 | `pnpm run run:web` |
| **Windows** | `engines/windows-desktop.ts`（基于 `e2e/engine` 的 Windows UIA + Win32 驱动）\* | Windows 10/11 x64 | 自动以 `--library <临时目录>` 隔离启动 `Yuyue.exe`，支持预写 `windows-prefs.json`（深浅色/英文/隐藏声音）与结束自动扫描 `yuyue.log` 崩溃 | `pnpm run run:windows` / `pnpm run test:windows:release` |
| **macOS** | `@e2e-dev/desktop`（Rust 原生 Accessibility 驱动） | macOS 13+（需授终端辅助功能与录屏权限） | 强制仅启动 Debug 版 `Yuyue.app`（拒绝回退正式版），以沙盒容器内 `-debugLibrary ~/yuyue-e2e-*` 与 `-debugNoKeychain 1` 隔离，保护真实书库与钥匙串 | `pnpm run run:macos` |
| **Android** | `@e2e-dev/mobile`（`agent-device`） | Windows / macOS / Linux + `adb` | 自动 `adb push` 测试夹具到 `/sdcard/Download/yuyue-fixtures/`，支持 `--apk` / `--fresh` | `pnpm run run:android` |
| **iOS** | `@e2e-dev/mobile`（`agent-device`） | macOS + Xcode Simulator / 已配对真机 | 自动将夹具写入 Simulator `Documents/yuyue-fixtures/`，免手动配置 WDA | `pnpm run run:ios` |

> \* **关于 Windows 桌面驱动的说明**：截至 `e2e@0.26.1` / `@e2e-dev/desktop@0.1.1`，上游 `@e2e-dev/desktop-win32-x64` 在 npm 上尚处于 `0.0.0` 占位阶段（Windows 支持已合并至上游 `main`，待下一版本发布）。本仓库通过 `e2e` 官方 `defineEngine` SPI（`engines/windows-desktop.ts` + `engines/windows-uia-helper.ps1`）原生接入 Windows UI Automation、Win32 输入与窗口截图，并附带语阅专用的 `yuyueWin` 夹具；待上游发布正式 Windows 驱动后可无缝切换。

## 目录结构

```text
e2e/
├── e2e.config.ts                       # 五端统一目标、模型解析、回放缓存与 HTML/JUnit 报告配置
├── package.json
├── .env.example                        # 模型（OpenAI 兼容 / 订阅登录 / OpenRouter / OpenAI / Anthropic / Gemini）与平台路径配置模板
├── engines/
│   ├── windows-desktop.ts              # 基于 e2e/engine 的 Windows UIA 桌面引擎与 yuyueWin 夹具
│   └── windows-uia-helper.ps1          # 常驻 PowerShell/C# UIA + Win32 输入与截图桥接进程
├── helpers/
│   ├── app-paths.ts                    # 五端构建产物与测试夹具路径探测
│   ├── fixtures.ts                     # 扩展 test（winTest）与跨端辅助函数
│   └── model.ts                        # 多模型/订阅自动解析（未配置 Key 时静默降级为纯确定性运行）
├── scripts/
│   ├── validate-suite.mjs              # CI 离线校验（零依赖、不消耗模型额度）
│   └── run-e2e.mjs                     # 五端统一启动器（含 Android 推送、iOS 夹具拷贝、macOS 书库隔离）
└── tests/
    ├── 01-empty-shelf-and-import.e2e.ts        # 四端：空书架、多格式导入、GBK、坏文件兜底
    ├── 02-reading-and-typography.e2e.ts        # 四端：翻页、目录跳转、纸张字号排版
    ├── 03-highlight-thought-and-export.e2e.ts  # 四端：选字划线、写/改/复制想法、Markdown 导出
    ├── 04-tts-listen-and-sleep.e2e.ts          # 四端：朗读、墨线逐句推进、睡眠定时
    ├── 05-foreign-lookup-and-vocab.e2e.ts      # 四端：外文点词查释义、生词本
    ├── 06-sync-and-snapshot.e2e.ts             # 四端：WebDAV 同步与 .yuyue 数据快照
    ├── 07-companion-voices-and-about.e2e.ts    # 四端：书伴目录、朗读声音、导出品牌、关于页
    ├── 08-web-reader-smoke.e2e.ts              # Web：共享书页翻页、换纸、双栏、模拟朗读（零模型调用）
    └── windows/                                # Windows 正式版发版前专项视觉验收（6 组 18 条用例）
        ├── 01-shelf-smoke.e2e.ts
        ├── 02-reader-visual.e2e.ts
        ├── 03-import-and-edge-cases.e2e.ts
        ├── 04-settings-and-persistence.e2e.ts
        ├── 05-companion-and-listening.e2e.ts
        └── 06-export-sync-and-about.e2e.ts
```

## 快速开始

### 1. 安装依赖

```sh
cd e2e
pnpm install
# 首次运行 Web 书页测试如需预先安装 Chromium（不手动装也会在首次运行时自动下载）：
pnpm exec e2e-web install chromium
```

### 2. 配置 AI 模型（仅 Agent 用例需要；确定性测试与缓存回放无需配置）

```powershell
Copy-Item .env.example .env
# 方式 A：在 .env 中填入 OpenAI 兼容端点（魔搭 ModelScope / DashScope / BigModel / 本机 Ollama）
# 方式 B：在 .env 中填入 OPENROUTER_API_KEY / OPENAI_API_KEY / ANTHROPIC_API_KEY / GOOGLE_GENERATIVE_AI_API_KEY
# 方式 C：复用已有订阅，运行 `pnpm exec e2e login openai`（或 github-copilot / opencode-console）并在 .env 设置 E2E_SUBSCRIPTION
```

### 3. 离线校验与环境体检（不消耗模型额度）

```sh
pnpm run validate         # 校验全部测试的 @parity / @fixtures / @platforms 与断言完整性
pnpm run typecheck        # TypeScript 严格类型检查
pnpm run list             # 列出五端收集到的全部测试与标签
pnpm run doctor:web       # 检查 Web 书页测试环境
pnpm run doctor:windows   # 检查 Windows Yuyue.exe 与 UI Automation
pnpm run doctor:macos     # 检查 macOS Yuyue.app、辅助功能与录屏权限
pnpm run doctor:android   # 检查 Android SDK / 设备与 agent-device
pnpm run doctor:ios       # 检查 Xcode / iOS Simulator 与 agent-device
```

### 4. 分端实测命令

```powershell
# Web 书页冒烟（零模型调用，秒跑）
pnpm run run:web
pnpm run run:web -- --headed

# Windows 确定性空书架无障碍树冒烟（零模型调用）
pnpm exec e2e run --target windows --tag deterministic

# Windows 正式版发版前全量视觉验收（6 组 18 条用例）
pnpm run test:windows:release
pnpm run test:windows:smoke       # 快速冒烟
pnpm run test:windows:settings    # 设置/书伴/朗读/导出/关于专项

# Windows 跨端 Layer 4 主线
pnpm exec e2e run --target windows --tag layer4

# macOS（在 Mac 上，先构建 Debug 版 Yuyue.app）
pnpm run run:macos

# Android（连真机或开模拟器）
pnpm run run:android
node scripts/run-e2e.mjs --target android --apk ../android/app/build/outputs/apk/debug/app-debug.apk --fresh

# iOS（在 Mac 上连真机或开 iOS Simulator）
pnpm run run:ios

# 查看交互式 HTML 报告（含步骤、截图、失败追踪）
pnpm run report
```

### 5. MCP 服务器（供编程助手实时操作应用）

```json
{
  "mcpServers": {
    "yuyue-e2e": {
      "command": "pnpm",
      "args": ["--dir", "e2e", "exec", "e2e", "mcp"]
    }
  }
}
```
