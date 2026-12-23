# 语阅 · 多端功能一致方案（五层防线 + e2e）

本文档记录语阅在**不更换现有技术栈**（Rust 核心 + TypeScript 书页 + Apple SwiftUI / Android Compose / Windows WinUI 3 三套原生壳）的前提下，确保 Mac、iPhone/iPad、Android、Windows 四端功能与行为一致的完整工程方案、工具选型、落地规范与首轮审计基线。

---

## 一、要解决的问题

语阅的共享层为 `core/yuyue-core`（Rust + UniFFI）和 `reader/`（TypeScript，运行在各端 WebView），但三套原生壳分别用 Swift、Kotlin、C# 实现。各端出现差异通常集中在三类位置：

1. **业务规则在三端各写一份**：设置校验、冲突判定、导出拼装、状态流转在原生端重复实现，改一端漏两端，导致同功能行为分叉。
2. **某端漏做或滞后**：新功能先在主平台上线，其他端缺少系统化的缺口清单，久而久之形成隐性欠账。
3. **WebView 内核与桥接漂移**：Apple 使用 WKWebView（WebKit），Android 使用系统 WebView（Chromium），Windows 使用 WebView2（Chromium）；JS ↔ 原生消息结构稍有变动就可能在某一端静默失效。

---

## 二、总体架构：五层防线（从下往上）

| 层 | 管什么 | 工具与做法 | 仓库产物 | 校验命令 |
|---|---|---|---|---|
| **第 0 层：逻辑下沉** | 杜绝三端各写一份业务逻辑 | 借鉴 Element X / Mozilla UniFFI / Crux 思路：非界面逻辑一律下沉到 `yuyue-core`，原生壳只管显示与系统接入 | 本文规范 + [PR 模板](../../.github/PULL_REQUEST_TEMPLATE.md) | 代码评审 + `audit-api-parity.mjs` |
| **第 1 层：功能对照表与 API 硬门禁** | 防止“某端漏做”，欠账显式可见并阻断 CI | 维护功能 × 四端矩阵 + 显式 API 豁免清单；CI 强检 `done` 项测试证据、四端（Mac / iOS / Android / Windows）UniFFI/书页 API 覆盖硬门禁，以及 PR 多端改动覆盖校验 | [docs/parity.yaml](../parity.yaml)<br>[docs/parity-exceptions.json](../parity-exceptions.json)<br>[scripts/check-parity.mjs](../../scripts/check-parity.mjs)<br>[scripts/audit-api-parity.mjs](../../scripts/audit-api-parity.mjs)<br>[scripts/check-platform-diff.mjs](../../scripts/check-platform-diff.mjs) | `node scripts/check-parity.mjs`<br>`node scripts/audit-api-parity.mjs`<br>`node scripts/check-platform-diff.mjs --since-tag` |
| **第 2 层：核心共享用例** | 同样输入，四语言输出完全一致 | 声明式 JSON 共享场景 + 四语言 UniFFI 运行器（Rust / C# / Swift / Kotlin）+ Rust `proptest` 属性测试 + `insta` 快照锁定 | [fixtures/conformance/](../../fixtures/conformance/)<br>[conformance.rs](../../core/yuyue-core/tests/conformance.rs) · [sync_properties.rs](../../core/yuyue-core/tests/sync_properties.rs) · [companion_properties.rs](../../core/yuyue-core/tests/companion_properties.rs) · [invariant_properties.rs](../../core/yuyue-core/tests/invariant_properties.rs) · [snapshots.rs](../../core/yuyue-core/tests/snapshots.rs)<br>[ConformanceTests.cs](../../windows/Yuyue.Tests/ConformanceTests.cs)<br>[ConformanceTests.swift](../../apple/YuyueSnapshotTests/ConformanceTests.swift)<br>[ConformanceTest.kt](../../android/app/src/test/java/app/yuyue/core/ConformanceTest.kt) | `cd core && cargo test --workspace --locked`<br>`dotnet test windows/Yuyue.Tests/Yuyue.Tests.csproj -c Release -p:Platform=x64`<br>Apple `xcodebuild test`<br>Android `./gradlew testDebugUnitTest` |
| **第 3 层：书页通信约定** | 约束 WebView 内核差异与 JS ↔ 原生消息格式 | 直接从 TS 类型生成 JSON Schema；Playwright 在 WebKit 与 Chromium 上做实时消息校验 + 三端桥接传输模拟 + 视觉不变量 / `toHaveScreenshot`；三端原生解析器各自跑契约单测 | [generate-schema.mjs](../../reader/scripts/generate-schema.mjs)<br>[bridge-messages.schema.json](../../reader/schema/bridge-messages.schema.json)<br>[reader-messages.json](../../fixtures/conformance/reader-messages.json)<br>[contract.spec.ts](../../reader/test/contract.spec.ts) · [visual.spec.ts](../../reader/test/visual.spec.ts)<br>三端 `ReaderBridgeContractTest*` | `cd reader && pnpm schema:check && pnpm typecheck && pnpm test` |
| **第 4 层：跨端界面冒烟（e2e）** | 真实用户主线在四端都能走通 | 采用 **[e2e](https://github.com/e2e-inc/e2e)**（`e2e` + `@e2e-dev/web` / `@e2e-dev/mobile` / `@e2e-dev/desktop` + Windows UIA 驱动），用一套 TypeScript 测试同时支持确定性无障碍定位器、自然语言 Agent 与动作回放缓存，覆盖 Windows / macOS / Android / iOS / Web 五端；CI 离线校验元数据、夹具与 `@parity` | [e2e/](../../e2e/README.md)<br>[tests/*.e2e.ts](../../e2e/tests/)<br>[run-e2e.mjs](../../e2e/scripts/run-e2e.mjs)<br>[validate-suite.mjs](../../e2e/scripts/validate-suite.mjs) | `node e2e/scripts/validate-suite.mjs`<br>`pnpm --dir e2e run run:<platform>` |
| **第 5 层：跨设备同步与旧库兼容** | 多端互相同步不出错、升级不丢旧数据 | 内置 RFC 4918 WebDAV 与 S3 SigV4 模拟服务 + 真实 `yuyue` CLI 多设备同步冲突模拟；冻结旧版本书库与 `.yuyue` 快照样本自动回归 | [scripts/sync-webdav-e2e.mjs](../../scripts/sync-webdav-e2e.mjs)<br>[scripts/sync-s3-e2e.mjs](../../scripts/sync-s3-e2e.mjs)<br>[fixtures/legacy/](../../fixtures/legacy/README.md)<br>[legacy_compat.rs](../../core/yuyue-core/tests/legacy_compat.rs) | `node scripts/sync-webdav-e2e.mjs`<br>`node scripts/sync-s3-e2e.mjs`<br>`cd core && cargo test -p yuyue-core --test legacy_compat --locked` |

### 工具选型说明

- **为什么第 4 层选 e2e 而不是拆成 Maestro + FlaUI + XCUITest**：`e2e`（`e2e-inc/e2e`）使用统一 TypeScript API（`screen` / `expect` / `agent.act` / `agent.assert`）覆盖 Web（Playwright）、Android/iOS（`@e2e-dev/mobile`）与 macOS（`@e2e-dev/desktop`），并通过官方 `defineEngine` SPI 原生扩展 Windows UI Automation（待上游 `@e2e-dev/desktop-win32-x64` 正式发版后可一键切换）；同时支持无障碍定位器零模型开销、验证后动作回放缓存（`.e2e/cache/` + `--strict-cache`）、单页 HTML 截图报告与 `e2e mcp` 实时调试。细节与边界逻辑仍交给第 2、3、5 层确定性测试。
- **截图快照（辅助）**：Apple 已有 `YuyueSnapshotTests`，Android 已有 Compose Preview Screenshot Testing，Playwright 已有 `toHaveScreenshot`；截图比对只用于各端与自己上一版防回归，不要求三端像素相同。
- **流程辅助（可选）**：`pstack` 的"验证技能 / 拿出真实运行证据再汇报"以及 Spec Kit / OpenSpec 的规格驱动思想，可用于约束 AI 辅助开发过程，但**最终兜底以本仓库的五层自动化校验和 CI 门禁为准**。

---

## 三、第 0 层：代码分层硬规则（Core-First）

### 必须放入 `core/yuyue-core`（Rust + UniFFI）
- 书籍解析、编码识别（UTF-8 / GBK）、分句、简繁转换、正则替换规则与排序
- 阅读进度计算、书架状态 / 合集 / 评分 / 标签 / 只留记录、划线 / 书签 / 生词本 / 今日回顾 / 每日阅读时长统计
- 阅读设置模型与默认值、我的纸配色计算
- HLC CRDT 同步日志、`SyncPart` 分部过滤、想法冲突检测与解决、`.yuyue` 数据快照
- 导出结构拼装（带划线 EPUB 等非平台 IO 部分）、剧本认人、声剧分角混音、有声书对齐、更新版本比较与更新日志解析

### 必须放入 `reader/`（TypeScript）
- 分页与滚动几何、中文标点挤压、墨线跟读、划线与搜索命中绘制、气泡模式 DOM 重排、外文点词与行间注释
- 所有 JS ↔ 原生通信结构必须先改 `reader/src/bridge.ts` / `settings.ts` / `marks.ts` / `foreign.ts`，然后运行 `cd reader && pnpm schema` 重新生成 Schema 并同步三端契约测试

### 只留在原生壳（`apple/`、`android/`、`windows/`）
- 原生控件布局、平台视觉风格与动画（如 Liquid Glass / Material / Mica）、手势、键盘快捷键、窗口与导航生命周期
- 系统能力接入：系统 TTS、锁屏 / 耳机 / 任务栏媒体控制、系统文件选择器、凭据存储（Keychain / Keystore / DPAPI）、本地音频播放与 ONNX 推理调度、iCloud / Google Drive / WebDAV 传输层

### 禁止事项
- 禁止在 Swift、Kotlin、C# 中各自重复实现一套业务规则；发现重复实现时优先下沉到 `yuyue-core` 并补充 `fixtures/conformance/` 用例。
- 禁止修改 `reader/src/bridge.ts` 字段而不更新 `reader/schema/bridge-messages.schema.json` 及三端解析测试。

### 朗读声音硬规则
- **任何涉及回退或自动切换声音的地方，都需要经过我的确认**；未经确认，禁止在代码中添加静默回退或自动切声逻辑。

---

## 四、各层细则

### 第 1 层：`docs/parity.yaml`、API 硬门禁与改动覆盖校验
- `status` 仅允许 `done`、`partial`、`planned`、`na`。
- `done` 必须提供至少一条 `tests` 证据，`scripts/check-parity.mjs` 会校验目标文件与符号真实存在、禁止跨端误填证据，并统计 `owner_layer` 含 `native` 的条目是否具备本端证据（`--strict-native` 可强制阻断仅凭共享 `rust:`/`conformance:`/`reader:` 顶包）。
- `partial`、`planned`、`na` 必须填写非空 `note` 说明缺口或原因。
- `scripts/audit-api-parity.mjs` 按 **Mac / iOS（按 `#if os(...)` 编译分支拆分）/ Android / Windows 四端** 扫描 `YuyueCore` 导出方法、顶层 `#[uniffi::export]` 函数、`window.yy.*` 接口与 16 种桥接消息，对照 [docs/parity-exceptions.json](../parity-exceptions.json) 严格校验：**凡存在未登记缺口、覆盖回归或已补齐的过期豁免，直接非零退出阻断 CI**（`--no-gaps` 可进一步阻断任何 `tracked_gap`）。
- `scripts/check-platform-diff.mjs` 在 PR CI 与发版前（`--since-tag`）核对代码改动是否出现“改动共享层却只接 1~2 端”或“跨端 `feat` 漏改某一端”，刻意平台专属需显式填写 `Platform-Parity: <原因>`。

### 第 2 层：核心共享用例 + 属性测试 + 快照
- 共享用例放在 `fixtures/conformance/*.json`（格式见 [fixtures/conformance/README.md](../../fixtures/conformance/README.md)），当前覆盖：
  - `01-import-and-dedup`（多格式导入、GBK 解码、去重、坏/空文件报错）
  - `02-progress-and-settings`（进度、全局设置重开持久化、单书设置覆盖与 HTML 契约）
  - `03-marks-search-and-delete-undo`（划线样式与想法、书内搜索、删书撤销）
  - `04-sync-two-devices-and-conflict`（双设备独立设置合并、离线想法冲突、`Both` 解决与幂等性）
  - `05-snapshot-and-sync-parts`（`SyncPart` 过滤回补、`.yuyue` 快照导出合并恢复）
  - `06-sentences-and-versions`（`page_sentences` 与 `compare_versions` 纯函数）
  - `07-review-stats-undo-and-rules`（今日回顾、每日阅读统计、书签/合集/我的纸/生词撤销、单书词频、替换规则排序、只留记录与清理已删文件）
  - `08-sentence-step-playback`（逐句朗读状态机、媒体键映射、智能回退抑制与悬浮胶囊坐标夹取）
  - `09-book-companion`（书伴文本版本、保守已读覆盖与防剧透边界、工具循环、引用核验与全书偏好）
  - `10-markdown-reading`（Markdown 域隔离 ID、GFM/标题锚点 HTML、代码+Emoji 搜索、UTF-16 划线、双设备同步与快照恢复）
- 属性测试覆盖：`sync_properties.rs`（CRDT 幂等性、乱序交换律与 ±24h 时钟偏差下并发想法不丢）、`companion_properties.rs`（严格防剧透不变量）、`invariant_properties.rs`（核心热路径与数据结构不变量）。
- `core/yuyue-core/tests/snapshots.rs` 用 `insta` 锁定中英混排断句、4 套纸张 HTML 头部与更新日志解析输出。

### 第 3 层：书页与原生通信契约
- `reader/scripts/generate-schema.mjs` 直接解析 TS 源码生成 Draft 2020-12 JSON Schema（`reader/schema/bridge-messages.schema.json`），零额外依赖，CI 运行 `pnpm schema:check` 防止漂移。
- `reader/test/contract.spec.ts` 在 WebKit（Apple）与 Chromium（Android / Windows）上验证所有规范样例和实时书页消息，并同时模拟三套桥接通道：`webkit.messageHandlers.yy`、`yyNative.postMessage`、`chrome.webview.postMessage`。
- `reader/test/visual.spec.ts` 验证纸张主题、墨水屏、双栏、划线与墨线的视觉不变量，支持通过 `YY_VISUAL=1` 开启 `toHaveScreenshot` 像素回归。
- Windows（`ReaderBridgeContractTests.cs`）、Apple（`ReaderBridgeContractTests.swift`）、Android（`ReaderBridgeContractTest.kt`）各自校验规范消息样例。

### 第 4 层：e2e 跨端主线测试
- 共享测试位于 `e2e/tests/`（8 套跨端主线 `01`–`08` + 6 组 Windows 发版前视觉验收 `tests/windows/01`–`06`），覆盖 Windows / macOS / Android / iOS / Web 五端，与 [testing.md](testing.md) 和 [docs/parity.yaml](../parity.yaml) 一一对应。
- `e2e/e2e.config.ts` 与 `e2e/scripts/run-e2e.mjs` 统一调度五端引擎：Windows 自动以 `Yuyue.exe --library <临时目录>` 隔离运行并在退出时扫描 `yuyue.log`，macOS 以 `-debugLibrary <临时目录>` 隔离，Android/iOS 自动推送或拷贝测试夹具，Web 自动拉起 `reader/scripts/serve.mjs` 并以零模型确定性断言执行。
- `e2e/scripts/validate-suite.mjs` 在 CI 离线校验所有测试文件的 `@parity`、`@fixtures`、`@platforms` 与断言完整性（不消耗模型额度）。

### 第 5 层：WebDAV / S3 同步模拟与旧书库兼容
- `scripts/sync-webdav-e2e.mjs` 内置 RFC 4918 WebDAV 服务（Basic Auth、`OPTIONS`/`MKCOL`/`PROPFIND`/`GET`/`PUT`/`DELETE`），也支持 `--webdav-url` 对接外部 WebDAV，使用真实 `yuyue` CLI 进程跑 4 条跨设备场景（双向同步含书文件、设置无冲突合并、离线想法冲突与 `both` 解决、删书传播不复活与幂等性）。
- `scripts/sync-s3-e2e.mjs` 内置 S3 对象存储模拟服务，校验 AWS Signature V4 签名、分页列举、自定义 `User-Agent`、双向同步与重收敛幂等性。
- `fixtures/legacy/` 冻结各历史版本的小书库与 `.yuyue` 快照（当前已冻结 `v0.1.3-sample`），由 `core/yuyue-core/tests/legacy_compat.rs` 在每次 `cargo test` 时自动验证原地打开与快照恢复零丢数。

---

## 五、代码级审计基线（最近核对：2026-12-08）

运行 `node scripts/audit-api-parity.mjs` 与 `node scripts/check-parity.mjs` 得到的全仓四端覆盖现状：

| 维度 | Mac | iOS | Android | Windows |
|---|---:|---:|---:|---:|
| `YuyueCore` UniFFI 方法（341 个） | 323 / 341 | 318 / 341 | 312 / 341 | 317 / 341 |
| 顶层 UniFFI 函数（44 个） | 36 / 44 | 39 / 44 | 40 / 44 | 37 / 44 |
| 书页 `window.yy.*`（38 个） | 34 / 38 | 31 / 38 | 28 / 38 | 32 / 38 |
| 桥接消息（16 种 Schema 类型） | 16 / 16 | 16 / 16 | 14 / 16 | 15 / 16 |
| [docs/parity.yaml](../parity.yaml)（38 项功能） | 37 done / 1 partial | 36 done / 1 partial / 1 N/A | 36 done / 1 partial / 1 N/A | 34 done / 3 partial / 1 N/A |

说明：全仓非四端齐平的 59 项接口已按类别显式登记在 [docs/parity-exceptions.json](../parity-exceptions.json) 并由 CI 强检（`platform_only`: 20、`equivalent_api`: 9、`cli_or_internal`: 8、`tracked_gap`: 22）：
- **平台特性路径差异（`platform_only`）**：macOS/Windows 的本地路径与 ZIP 关联（`link_book` / `link_zip_entry` / `source_file`）与局域网录音发送端 vs Android SAF 外链（`link_external_book` / `materialize_cache_path`）、移动端竖向胶囊拖拽计算（`capsule_*`）、桌面右键 `context` 消息等。
- **已知真实跨端欠账（`tracked_gap`，22 项）**：每章摘要（`chapter_summaries` / `yy.setChapterSummary` / `chapterSummary` 仅 Apple）、多书研究笔记与撤权（`companion_research_*` 仅 Windows 包装未接 UI）、`book_has_dialogue`（缺 Windows）、`word_counts`（仅 Mac）、`yy.markRect` / `yy.select`（缺 Android）等。

---

## 六、日常开发与发版流程

### 新增或补齐一个功能
1. **核心与契约先行**：在 `core/yuyue-core` 实现并导出 UniFFI 接口；若涉及多端共享行为，在 `fixtures/conformance/` 补 JSON 场景用例。
2. **书页更新**（若涉及阅读页）：修改 `reader/src/` 后执行 `cd reader && pnpm schema && pnpm build && pnpm test`。
3. **原生端接入**：默认同步接入 Mac / iOS / Android / Windows；暂缓或不适用端在 `docs/parity.yaml` 与 `docs/parity-exceptions.json` 写明 `status`/`category` 与原因。
4. **更新对照表与主线测试**：更新 `docs/parity.yaml`，必要时同步 `e2e/tests/`。
5. **本地一键验证**：
   ```sh
   node scripts/check-parity.mjs
   node scripts/audit-api-parity.mjs
   node scripts/check-platform-diff.mjs --working-tree
   node e2e/scripts/validate-suite.mjs
   cd core && cargo test --workspace --locked
   cd reader && pnpm schema:check && pnpm typecheck && pnpm test
   node scripts/sync-webdav-e2e.mjs
   node scripts/sync-s3-e2e.mjs
   ```
   Windows 端额外执行：
   ```powershell
   dotnet test windows/Yuyue.Tests/Yuyue.Tests.csproj -c Release -p:Platform=x64 --verbosity minimal
   ```

### 运行 e2e 跨端实测与云端 UI 冒烟
```powershell
cd e2e
pnpm install
copy .env.example .env      # 如需跑自然语言 Agent 用例，填入模型 Key 或运行 `pnpm exec e2e login`
pnpm run typecheck          # 严格类型检查（CI 必跑）
pnpm run run:web            # 零模型调用秒跑真实 #frame Web 书页冒烟（CI 必跑）
pnpm run doctor:windows     # 体检 Windows 环境与 Yuyue.exe
pnpm run test:windows:release # 自动拉起隔离临时书库的 Yuyue.exe 并生成 .e2e/report.html
```
本机不方便测 Windows / iOS / Android 时，可直接触发云端多端 UI 冒烟与截图画廊（`.github/workflows/ui-smoke.yml`）：
```sh
gh workflow run ui-smoke.yml -f targets=all   # 可选 windows / ios / macos / android
```
其他平台详见 [e2e/README.md](../../e2e/README.md) 与 [e2e/AGENTS.md](../../e2e/AGENTS.md)。

### 每次正式发版前
1. 运行 `node scripts/check-platform-diff.mjs --since-tag` 复核本版所有 `feat` 提交的四端覆盖矩阵，确认无意外漏端。
2. 冻结该版本的最小书库与 `snapshot.yuyue` 样本进 `fixtures/legacy/v<x.y.z>-sample/`（见 [fixtures/legacy/README.md](../../fixtures/legacy/README.md)），确认 `cargo test -p yuyue-core --test legacy_compat --locked` 全绿。
3. 确认 CI 中 `parity`、`core`、`reader`、`l10n`、`android`、`apple`、`windows` 全部通过。
