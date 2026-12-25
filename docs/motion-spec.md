# 语阅全端动效规范（Motion Spec）

> **核心原则**：在合适的位置用合适的动画——高频效率工具如 **Arc / Dia / Rex** 零延迟响应，手势与空间转场如 **Telegram / 樱读 / 轻小说文库** 物理跟手、随时可打断、不发黏、不弹跳过度。

本文档是 **macOS / iOS / Android / Windows / `reader/`** 五端共享的动效宪法，配套自动门禁 `node scripts/check-motion.mjs`（CI 阻断任何新增违规）。

---

## 1. 四级频率与动效决策表

新增任何交互前，先按使用频率与触发方式落档，**不得随意手填毫秒与曲线**：

| 档位 | 适用场景 | 时长 / 曲线 | 规则 |
|---|---|---|---|
| **Tier 0：瞬达（0ms）** | **100+/天键盘快捷键与焦点移动**：`⌘K`/`Ctrl+K` 快速搜索、`⌘F`、`⌘J`、方向键列表切换、墨水屏模式（`EInk.on`） | **0ms（无动画）** | 高频效率动作永远不等动画；避免弹窗二次叠加淡入闪烁 |
| **Tier 1：微交互与浮层（80–160ms）** | 按压缩放（`press: 80ms`, `scale: 0.97`）、悬停/图标切换（`quick: 140ms`）、锚点菜单/选词卡/气泡（`popover: 160ms`） | 强 `ease-out`：`cubic-bezier(0.23, 1, 0.32, 1)` | 浮层必须**锚定触发点**做 `0.94 → 1` + 透明度过渡，严禁 `scale(0)` 或从屏幕中心弹出 |
| **Tier 2：面板、导航与手势（220–280ms 物理弹簧）** | 书架开书 Hero、全屏推进/返回（Android 视差 + 预测返回 / iOS Zoom）、侧栏与底部胶囊、翻页与灯箱拖拽 | **临界阻尼弹簧** `ζ = 1.0`（response ≤ 280ms）；仅带物理甩动惯性时允许 `ζ ≈ 0.84–0.88` | 必须 **1:1 跟手、动画中途可打断接住、松手传递初速度（velocity handoff）并投射落点、边缘带橡皮筋阻尼** |
| **Tier 3：离场与降级（≤ 120ms / 0ms）** | 所有关闭/收起/消失（`exit: 120ms`）；系统「减弱动态效果」与墨水屏 | `exit` 必须用 `ease-out`（严禁 `ease-in`）；降级时仅短淡入或 0ms 瞬切 | 离场永远快于入场；降级下禁止位移、禁止 `scroll-behavior: smooth`、禁止无限循环装饰动效 |

---

## 2. 跨端单一 Token 源

所有时长定义在 [`design/tokens.json`](../design/tokens.json)（修改后运行 `node design/generate.mjs` 同步五端）：

| 语义 | `tokens.json` | Apple (`YYMotion` / `YYDuration`) | Android (`YYMotion` / `YYDuration`) | Windows (`YYMotion` / `YYDuration`) | `reader/` CSS |
|---|---:|---|---|---|---|
| 按压反馈 | `press: 80` | `YYMotion.press` (`0.08s`) | `YYMotion.press()` (`80ms`) | `YYMotion.PressMs` (`80ms`) | `--yy-motion-press` |
| 微交互 / 悬停 | `quick: 140` | `YYMotion.quick` (`0.14s`) | `YYMotion.quick()` (`140ms`) | `YYMotion.QuickMs` (`140ms`) | `--yy-motion-quick` |
| 锚点浮层 | `popover: 160` | `YYMotion.popover` (`0.16s`) | `YYMotion.popover()` (`160ms`) | `YYMotion.PopoverMs` (`160ms`) | `--yy-motion-popover` |
| 标准面板 / 状态 | `standard: 220` | `YYMotion.standard` (`0.22s` 弹簧) | `YYMotion.standard()` (弹簧) | `YYMotion.StandardMs` (`220ms`) | `--yy-motion-standard` |
| 布局 / 路由弹簧 | `layout: 280` | `YYMotion.layout` (`0.28s` 弹簧) | `YYMotion.layout()` (弹簧) | `YYMotion.LayoutMs` (`280ms`) | `--yy-motion-layout` |
| 离场 | `exit: 120` | `YYMotion.exit` (`0.12s` ease-out) | `YYMotion.exit()` (`120ms` ease-out) | `YYMotion.ExitMs` (`120ms` ease-out) | `--yy-motion-exit` |
| 标准缓出曲线 | — | `.timingCurve(0.23, 1, 0.32, 1, ...)` | `YYMotion.EaseOut` | `YYMotion.EaseOut` (Composition Bezier) | `var(--yy-ease-out)` |
| 抽屉/翻页缓出 | — | `.timingCurve(0.32, 0.72, 0, 1, ...)` | `YYMotion.DrawerEase` | `YYMotion.DrawerEase` | `var(--yy-ease-drawer)` |

---

## 3. 硬性禁令（由 `scripts/check-motion.mjs` 自动拦截）

1. **禁止 `ease-in` / `EasingMode.EaseIn`**：起步发黏、拖慢响应；入场和离场一律用强 `ease-out` 或弹簧。
2. **禁止 `transition: all`**：会意外动画化布局属性并造成重排，必须显式写出 `transform`、`opacity`、`background-color` 等。
3. **禁止 `scale(0)` / `scaleEffect(0)`**：物体不会凭空从零点膨胀，浮层缩放起点控制在 `0.92–0.96`。
4. **禁止布局属性动画与主线程帧循环**：
   - CSS `@keyframes` 禁止动画化 `width`、`height`、`top`、`left`、`margin`、`padding`（改用 `transform: scaleX/scaleY/translate3d` + `opacity`）。
   - Windows WinUI 禁止 `EnableDependentAnimation = true`，禁止用 `DispatcherTimer` 逐帧改 `.Height`/`.Width`。
   - Android 禁止在包裹 `WebView` 的父容器上动画化 `.padding` 或直接缩放 `WebView`（Android 15/16 HWUI 限制：开书封面 Hero 必须在 `WebView` 之上的独立 Compose 覆盖层渲染）。
5. **禁止 Compose 写无缓动裸 `tween(N)`**：Compose 默认 `FastOutSlowInEasing` 带缓入；所有正时长 `tween` 必须传 `easing = YYMotion.EaseOut` 或直接调用 `YYMotion.*`。
6. **禁止 WinUI DrillIn 风格路由微移**：Android 页面推进使用全宽视差弹簧（`100% → 0%` + 底页 `-24%` 视差）与 `PredictiveBackHandler`，禁止 `it / 6` 微移淡入。
7. **禁止绕过降级开关**：
   - `reader/src/` 禁止裸写 `behavior: 'smooth'`，必须通过统一辅助函数检查 `data-yy-motion="reduced"`、`data-yy-eink="1"` 及 `prefers-reduced-motion`。
   - 触控设备 `:hover` 样式必须包在 `@media (hover: hover) and (pointer: fine)` 中，防止手机点击后悬停态粘滞。
8. **禁止手势不可打断**：翻页、胶囊拖拽、灯箱关闭在动画中途按下必须立即接管当前位置并支持继续拖动；松手必须把速度（velocity）传入弹簧并做落点投射。

---

## 4. 自检与豁免

开发和提交前运行：

```sh
node scripts/check-motion.mjs --diff
node scripts/check-motion.mjs
```

极少数有明确物理/平台理由的特例，可在该行末尾标注 `// motion-check: ignore`（CSS 用 `/* motion-check: ignore */`）并紧跟一句话原因。
