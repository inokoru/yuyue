# Project Rules

## Start Here (Map & Lessons)

- **改代码前先读 [LESSONS.md](LESSONS.md)**：记录近期合并代码与测试中真实踩过的坑；同类问题反复出现 3 次以上会晋升为本文件规则或 `scripts/check-*.mjs` 门禁。
- **改用户可见文案前先读 [docs/copy-style.md](docs/copy-style.md)**：统一语气（平实中性工具腔）、标准术语表与标点规范，并用 `node scripts/check-copy.mjs --diff --list` 自检。
- **改动画、转场或手势前先读 [docs/motion-spec.md](docs/motion-spec.md)**：按四级频率法选择 `YYMotion` 语义档位，禁止 `ease-in` / `scale(0)` / 布局属性 `@keyframes` / 无缓动裸 `tween()` / WinUI DrillIn 微移，并用 `node scripts/check-motion.mjs --diff` 自检。
- **按目录读本端指南**（避免把五种语言栈塞进同一份上下文）：
  - [core/AGENTS.md](core/AGENTS.md)（Rust + UniFFI + Conformance）
  - [reader/AGENTS.md](reader/AGENTS.md)（TypeScript WebView + Bridge Schema + Playwright）
  - [apple/AGENTS.md](apple/AGENTS.md)（macOS / iOS Swift 6 + Sandbox/Keychain 隔离）
  - [android/AGENTS.md](android/AGENTS.md)（Kotlin Compose + DEX 上限 + 无模拟器截图验证）
  - [windows/AGENTS.md](windows/AGENTS.md)（WinUI 3 C# 12 + Mac 上改 Windows 防坑）
  - [e2e/AGENTS.md](e2e/AGENTS.md)（确定性优先 + `yy.*` 测试 ID + 安全隔离）

## Enforcement

| Mistake | What stops it |
|---|---|
| 用错误文案里的子串决定失败类型 | `CoreError` 的 `Empty`、`TooLarge`、`PasswordProtected`、`PermissionDenied`、`OutOfSpace`（`core/yuyue-core/src/error.rs`）；`node scripts/check-error-kinds.mjs` |
| UniFFI 类型占用 C# 的 `TimeSpan` | 音频区间用 `AudioSpan`（`core/yuyue-core/src/audiobook/api.rs`）；`node scripts/check-csharp-name-collisions.mjs` |
| 书页通信结构与三端解析漂移 | `node reader/scripts/generate-schema.mjs --check` + 三端 `ReaderBridgeContractTest*` |
| 多端 API / 功能静默漏接 | `node scripts/audit-api-parity.mjs`、`node scripts/check-parity.mjs`、`node scripts/check-platform-diff.mjs` |
| AI 写出怪文案 / 术语漂移 / 弯引号 / 营销词 | [docs/copy-style.md](docs/copy-style.md)；`node scripts/check-copy.mjs`（CI 阻断新增）+ `node scripts/check-copy.mjs --diff --list` |
| 写出 Win 感微移 / `ease-in` 发黏 / 布局重排动画 / 无视减动效 | [docs/motion-spec.md](docs/motion-spec.md)；`node scripts/check-motion.mjs`（CI 阻断新增）+ `node scripts/check-motion.mjs --diff` |

## 禁止靠猜文案与堆砌硬编码词表做控制流

1. **不猜外部服务端返回文案**
   - 第三方接口（LLM、TTS、笔记导出、网盘/OPDS 等）的错误分流，只依据 **HTTP 状态码** 或 **官方文档明确定义的结构化错误码字段**（如 `error.code`、`detail.status`、`base_resp.status_code`）。
   - 未覆盖的错误把服务端原始 `message` 透传给用户。

2. **不用本地化 UI 文案做程序分支**
   - 跨模块传递错误或状态必须使用**类型化枚举 / 错误码**（如 `CompanionError.Kind`、`BlockedBook`、`HttpStatusException.Kind`、`Failure.httpCode`），禁止对面向用户的中文或本地化提示文本做字符串匹配。

3. **已有结构化字段直接透传，禁止拍扁再反猜**
   - 上游已经拥有结构化数据（如 `ActEmotion`、`CharacterGender`、`CharacterAge`、句级 `skipReason`、说话人列表）时，直接透传到消费端；禁止先拼成自然语言提示词/描述，再在下游用关键词反推。

4. **禁止特例硬编码与无边界短子串匹配**
   - 禁止在通用逻辑里写死特定书名/角色名/主播名/演示词表（如 `"向宝玉"`、`"苏"`、`"Clara"`、演示词汇）。
   - 若因外部协议缺失确实必须对英文标签做有限匹配，必须使用词边界（如 `\b` 或 `(?:^|[^a-z])...(?:[^a-z]|$)`），禁止裸 `contains("ad" / "man" / "b")` 这类会误伤正常单词的子串匹配。

5. **稳定标识与映射禁止使用进程内随机哈希**
   - 禁止用 Swift `hashValue` 或 .NET `string.GetHashCode()` 做稳定 ID、角色音色分配或确定性种子；改用稳定业务键、顺序索引或确定性哈希（FNV-1a / SHA-256）。

6. **修启发式误判先做减法，禁止拿更长词表“打地鼠”**
   - 当某条关键词猜测出现误判时，优先选择**删除猜测、改用结构化字段/状态码，或交给模型/用户处理**，而不是继续往硬编码词表里追加更多同义词或例外列表。

## 界面文案与术语硬规则

1. **先查规范，不凭感觉造词**：新增或修改任何用户可见文案前先读 [docs/copy-style.md](docs/copy-style.md)，严格遵循平实中性工具软件腔、标准术语表（`书架`/`密钥`/`编辑想法`/`更改样式`/`声剧`/`系统字体`等）与直角引号 `「…」`。
2. **跨端同文，禁止四端各自发挥**：涉及跨端功能的文案先定唯一一份中文清单，四端直接照抄同一份原文并同步 `en` / `zh-Hant` 词表。
3. **自动门禁 + 交付附文案表**：改完必跑 `node scripts/check-copy.mjs --diff --list`（CI 跑全量基线 `node scripts/check-copy.mjs` 拦截任何新增违规）；凡本次改动新增或修改 **≥ 3 条**用户可见文案，交付回复中必须附一张精简的「新增/改动文案表」供快速审阅。

## 四端功能对齐硬规则（macOS / iOS / Android / Windows）

1. **默认四端对齐，支持“两阶段交付”以降低探索期返工**
   - 语阅包含 **macOS、iOS（含 `apple/Yuyue/Phone/` 与共享 SwiftUI 视图）、Android、Windows** 四套原生界面。
   - **常规跨端改动**：凡新增或改动用户可见功能、设置项、阅读器交互、书架/笔记/PDF/听书体验、Core UniFFI 接口或 `reader/` 书页能力，默认必须同步落地四端，禁止静默漏端。
   - **探索型新功能（两阶段交付，推荐）**：
     - **Stage A（主端打样定稿）**：新功能在交互/手感未定型前，可先在主平台（`core/` + `reader/` + macOS）跑通并多轮微调，提交信息显式标注 `Platform-Parity: stage-a(<feature>)`，并将暂缓接口记入 `docs/parity-exceptions.json`（`tracked_gap`），避免交互还在改时把四端来回返工。
     - **Stage B（契约冻结后分端并行）**：主端体验定型后，按冻结的 Spec 与 Core/Reader 契约分端并行落地 iOS / Android / Windows（每个 Agent 只扛单一语言栈 + 对应目录 `AGENTS.md`），发版前通过 `node scripts/check-platform-diff.mjs --since-tag` 与 `audit-api-parity.mjs` 清零欠账。

2. **非 UI 逻辑优先下沉，禁止真欠账靠“假覆盖”蒙混**
   - 纯业务规则、几何/解析计算、状态流转优先写入 `core/yuyue-core` 或 `reader/`，避免在 Swift / Kotlin / C# 重复写三份。
   - 必须把新接口接到真实 UI 入口；禁止只在 Service/Helper 包装或单元测试里调用而不接界面，造成覆盖审计“假绿”。

3. **动代码必过三道多端硬门禁**
   - `node scripts/audit-api-parity.mjs`：四端（Mac / iOS / Android / Windows）扫描 Core 方法、顶层 UniFFI 函数、`window.yy.*` 与桥接消息，**存在未登记缺口、回归或过期豁免会直接报错（exit 1）**；确属平台专属或经用户确认暂缓项，必须显式写入 `docs/parity-exceptions.json` 并写明原因。
   - `node scripts/check-parity.mjs`：新增或补齐大功能同步更新 `docs/parity.yaml`；`owner_layer` 含 `native` 的条目，每端标 `done` 时必须补充本端证据（`apple:` / `android:` / `windows:` / `e2e:`），禁止四端复制同一条共享 `rust:` / `conformance:` 测试顶包。
   - `node scripts/check-platform-diff.mjs --working-tree`：核对本次改动是否出现“动了共享层却只接部分端”或“跨端 `feat` 漏了某一端”；刻意单端/双端改动需在提交信息或 PR 说明写明 `Platform-Parity: <原因>`。

4. **交付前强制汇报四端矩阵**
   - 每次涉及跨端功能的改动结束时，回复中必须明确列出 **macOS / iOS / Android / Windows** 四端状态（已实现 / 原本已有 / 平台不适用 / 未接及原因）；任何未接完的端必须显式标出并请用户确认，绝不静默略过。
   - 完整五层架构见 `docs/dev/multi-platform-architecture.md`。
