# Project Rules

## 禁止靠猜文案与堆砌硬编码词表做控制流

1. **不猜外部服务端返回文案**
   - 第三方接口（LLM、TTS、笔记导出、网盘/OPDS 等）的错误分流，只依据 **HTTP 状态码** 或 **官方文档明确定义的结构化错误码字段**（如 `error.code`、`detail.status`、`base_resp.status_code`）。
   - 未覆盖的错误一律把服务端原始 `message` 透传给用户，禁止用 `contains("token" / "次" / "频繁" / "余额" / "上限" ...)` 臆测服务端会返回什么文案，也禁止在“清理”时用一个更长的猜词表替换原来的短词表。

2. **不用本地化 UI 文案做程序分支**
   - 跨模块传递错误或状态必须使用**类型化枚举 / 错误码**（如 `CompanionError.Kind`、`BlockedBook`、`HttpStatusException.Kind`、`Failure.httpCode`），禁止对面向用户的中文或本地化提示文本做字符串匹配。

3. **已有结构化字段直接透传，禁止拍扁再反猜**
   - 上游已经拥有结构化数据（如 `ActEmotion`、`CharacterGender`、`CharacterAge`、句级 `skipReason`、说话人列表）时，直接透传到消费端；禁止先拼成自然语言提示词/描述，再在下游用关键词反推。

4. **禁止特例硬编码与无边界短子串匹配**
   - 禁止在通用逻辑里写死特定书名/角色名/主播名/演示词表（如 `"向宝玉"`、`"苏"`、`"Clara"`、演示词汇）。
   - 若因外部协议缺失确实必须对英文标签做有限匹配，必须使用词边界（如 `\b` 或 `(?:^|[^a-z])...(?:[^a-z]|$)`），禁止裸 `contains("ad" / "man" / "b")` 这类会误伤正常单词的子串匹配。

5. **稳定标识与映射禁止使用进程内随机哈希**
   - 见 Enforcement 表。

6. **修启发式误判先做减法，禁止拿更长词表“打地鼠”**
   - 当某条关键词猜测出现误判时，优先选择**删除猜测、改用结构化字段/状态码，或交给模型/用户处理**，而不是继续往硬编码词表里追加更多同义词或例外列表。

## Enforcement

| Mistake | What stops it |
|---|---|
| 用 Swift `hashValue` 或 .NET `GetHashCode()` 做稳定 ID、角色音色或确定性种子 | `node scripts/check-stable-ids.mjs`。改用业务键、顺序索引或 FNV-1a / SHA-256。相等性实现里的 `StringComparer.GetHashCode` 除外 |
