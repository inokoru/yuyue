import Foundation
import os
import YuyueCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Where 书伴's answers come from: the model on this device, or a service the
/// user added with their own key. No service of ours sits in between; keys stay in the
/// app's own store and are not synced. 添加服务商 picks from `catalog`, grouped by how it's reached
/// (登录 / API Key / 本机和局域网), or adds one of the user's own
/// (any OpenAI-shaped address). The logos are in shared/provider-icons.
struct CompanionProvider: Hashable, Identifiable {
    /// How it's asked.
    enum Kind { case apple, anthropic, openAI }
    /// Its group in 添加服务商: how it's reached.
    enum Group: CaseIterable {
        /// Signed in to on its own page (OpenRouter's sign-in for apps); a key can still be pasted.
        case signIn
        case key
        /// A model or gateway on this computer or the network: Ollama, LM Studio, magpie.
        case local

        var title: String {
            switch self {
            case .signIn: String(localized: "登录账号")
            case .key: String(localized: "API 密钥")
            case .local: String(localized: "本机和局域网")
            }
        }
    }

    let id: String
    let title: String
    var kind = Kind.openAI
    var group = Group.key
    /// Who the bill goes to, for the key form.
    var account = String(localized: "服务商")
    var defaultModel = ""
    /// Lighter/cheaper model for bulk fast-tier tasks (e.g. scene attribution, homophone polish).
    var defaultFastModel = ""
    var retiredDefault: String?
    var defaultURL: URL?
    var keyHint = "sk-…"
    /// What else it's searched by: its company, its Chinese name.
    var aliases = ""
    /// A line under its name in 添加服务商.
    var blurb: String?
    /// Sent when no key is filled in: magpie's gateway takes any.
    var defaultKey = ""

    static let apple = CompanionProvider(id: "apple", title: String(localized: "Apple 智能"), kind: .apple, group: .local)

    /// What 添加服务商 offers, in its order. The OpenAI-shaped ones differ only in address.
    static let catalog: [CompanionProvider] = [
        .init(id: "openrouter", title: "OpenRouter", group: .signIn, account: "OpenRouter", defaultModel: "openrouter/auto",
              defaultURL: URL(string: "https://openrouter.ai/api/v1/"), keyHint: "sk-or-…",
              blurb: String(localized: "登录即可使用，一个账号支持数百款模型")),
        .init(id: "claude", title: "Claude", kind: .anthropic, account: "Anthropic", defaultModel: "claude-sonnet-4-6", defaultFastModel: "claude-haiku-4-5", retiredDefault: "claude-sonnet-4-5",
              defaultURL: URL(string: "https://api.anthropic.com/v1/"), keyHint: "sk-ant-…", aliases: "anthropic 克劳德"),
        .init(id: "openai", title: "OpenAI", account: "OpenAI", defaultModel: "gpt-5.4-mini", defaultFastModel: "gpt-5.4-mini", retiredDefault: "gpt-5-mini",
              defaultURL: URL(string: "https://api.openai.com/v1/"), aliases: "chatgpt gpt"),
        .init(id: "gemini", title: "Gemini", account: "Google", defaultModel: "gemini-2.5-flash", defaultFastModel: "gemini-2.5-flash",
              defaultURL: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/"), keyHint: "AIza…", aliases: "google 谷歌"),
        .init(id: "deepseek", title: "DeepSeek", account: "DeepSeek", defaultModel: "deepseek-chat", defaultFastModel: "deepseek-chat",
              defaultURL: URL(string: "https://api.deepseek.com/v1/"), aliases: "深度求索"),
        .init(id: "dashscope", title: String(localized: "通义千问"), account: String(localized: "阿里云百炼"), defaultModel: "qwen-plus", defaultFastModel: "qwen-turbo",
              defaultURL: URL(string: "https://dashscope.aliyuncs.com/compatible-mode/v1/"), aliases: "qwen 阿里 百炼 dashscope"),
        .init(id: "moonshot", title: "Kimi", account: String(localized: "月之暗面"), defaultModel: "kimi-k2-turbo-preview", defaultFastModel: "kimi-k2-turbo-preview",
              defaultURL: URL(string: "https://api.moonshot.cn/v1/"), aliases: "moonshot 月之暗面"),
        .init(id: "zhipu", title: String(localized: "智谱 GLM"), account: String(localized: "智谱"), defaultModel: "glm-4.6", defaultFastModel: "glm-4-flash",
              defaultURL: URL(string: "https://open.bigmodel.cn/api/paas/v4/"), aliases: "zhipu glm z.ai 清言"),
        .init(id: "volcengine", title: String(localized: "豆包"), account: String(localized: "火山引擎"), defaultModel: "doubao-seed-1-6-250615", defaultFastModel: "doubao-seed-1-6-flash-250615",
              defaultURL: URL(string: "https://ark.cn-beijing.volces.com/api/v3/"), aliases: "doubao 火山引擎 volcengine 字节"),
        .init(id: "siliconflow", title: String(localized: "硅基流动"), account: String(localized: "硅基流动"), defaultModel: "deepseek-ai/DeepSeek-V3", defaultFastModel: "deepseek-ai/DeepSeek-V3",
              defaultURL: URL(string: "https://api.siliconflow.cn/v1/"), aliases: "siliconflow"),
        .init(id: "minimax", title: "MiniMax", account: "MiniMax", defaultModel: "MiniMax-M2", defaultFastModel: "MiniMax-M2",
              defaultURL: URL(string: "https://api.minimaxi.com/v1/"), aliases: "海螺 稀宇"),
        .init(id: "xai", title: "Grok", account: "xAI", defaultModel: "grok-4", defaultFastModel: "grok-3-mini",
              defaultURL: URL(string: "https://api.x.ai/v1/"), keyHint: "xai-…", aliases: "xai"),
        .init(id: "mistral", title: "Mistral", account: "Mistral", defaultModel: "mistral-small-latest", defaultFastModel: "mistral-small-latest",
              defaultURL: URL(string: "https://api.mistral.ai/v1/"), keyHint: ""),
        .init(id: "groq", title: "Groq", account: "Groq", defaultModel: "llama-3.3-70b-versatile", defaultFastModel: "llama-3.1-8b-instant",
              defaultURL: URL(string: "https://api.groq.com/openai/v1/"), keyHint: "gsk_…"),
        // On a phone "localhost" is the phone: the address is left to fill.
        .init(id: "magpie", title: "magpie", group: .local, defaultURL: local(3425, host: "127.0.0.1"),
              keyHint: String(localized: "局域网使用时需填写网关密钥"), aliases: "喜鹊 网关 gateway",
              blurb: String(localized: "连接本机或局域网中的 magpie 模型网关"), defaultKey: "magpie"),
        .init(id: "ollama", title: "Ollama", group: .local, defaultURL: local(11434), keyHint: String(localized: "不用填")),
        .init(id: "lmstudio", title: "LM Studio", group: .local, defaultURL: local(1234), keyHint: String(localized: "不用填")),
    ]

    private static func local(_ port: Int, host: String = "localhost") -> URL? {
        #if os(macOS)
        URL(string: "http://\(host):\(port)/v1/")
        #else
        nil
        #endif
    }

    /// One of the user's own: any OpenAI-shaped address, under a name they give it.
    static func custom(_ title: String, id: String = "custom." + UUID().uuidString.prefix(8).lowercased()) -> CompanionProvider {
        CompanionProvider(id: id, title: title, keyHint: String(localized: "可不填"))
    }

    var isCustom: Bool { id.hasPrefix("custom.") }

    /// Local models and the user's own addresses may go without.
    var needsKey: Bool { group != .local && !isCustom && kind != .apple }

    /// Whether calls to this provider typically bill the user's cloud API account.
    var isPaidCloud: Bool { kind != .apple && group != .local }

    /// Its logo in the asset catalogue (`scripts/provider-icons.py`); the user's own have none.
    var logo: String? { isCustom || kind == .apple ? nil : "provider-\(id)" }

    var urlHint: String {
        if let defaultURL { return defaultURL.absoluteString }
        if id == "magpie" { return String(localized: "比如 http://192.168.1.5:3425/v1") }
        return group == .local ? String(localized: "比如 http://192.168.1.5:11434/v1") : "https://…/v1"
    }

    var detail: String? {
        kind == .apple ? String(localized: "在这台设备上，不联网") : nil
    }

    /// The first letter, on its little square.
    var mark: String { String(title.prefix(1)).uppercased() }

    /// A catalog entry or one of the user's own, by its id.
    static func find(_ id: String) -> CompanionProvider? {
        if id == apple.id { return apple }
        if let p = catalog.first(where: { $0.id == id }) { return p }
        guard id.hasPrefix("custom."), let name = UserDefaults.standard.string(forKey: "companion.name.\(id)") else { return nil }
        return custom(name, id: id)
    }

    /// The services the user added, in the order they were added.
    static var added: [CompanionProvider] {
        (UserDefaults.standard.stringArray(forKey: "companion.added") ?? []).compactMap(find)
    }

    /// `catalog` less what's already added, matching what's typed in its name, id or aliases.
    static func available(matching query: String) -> [CompanionProvider] {
        let taken = Set(added.map(\.id))
        let q = query.lowercased().filter { !" -_.".contains($0) }
        return catalog.filter { p in
            !taken.contains(p.id) && (q.isEmpty || "\(p.id)\(p.title)\(p.aliases)".lowercased().filter { $0 != " " }.contains(q))
        }
    }
}

/// The chosen engine and how to reach it.
struct CompanionConfig: Equatable {
    var provider: CompanionProvider
    var key: String
    var model: String
    /// Empty: the service's own address.
    var url: String
    /// Optional lightweight model override for fast-tier batch tasks; empty uses automatic pairing.
    var fastModel: String = ""

    static var current: CompanionConfig {
        get {
            let id = UserDefaults.standard.string(forKey: "companion.provider") ?? ""
            if let p = CompanionProvider.added.first(where: { $0.id == id }) {
                return saved(p)
            }
            if !Companion.isAppleSupported {
                if let ready = CompanionProvider.added.first(where: { saved($0).isReady }) {
                    return saved(ready)
                }
                if let first = CompanionProvider.added.first {
                    return saved(first)
                }
            }
            return saved(.apple)
        }
        set {
            if newValue.provider.kind == .apple && !Companion.isAppleSupported { return }
            newValue.save()
            UserDefaults.standard.set(newValue.provider.id, forKey: "companion.provider")
        }
    }

    /// True when no third-party provider is configured and this device does not support Apple Intelligence.
    var isUnconfiguredFallback: Bool {
        provider.kind == .apple && !Companion.isAppleSupported
    }

    fileprivate var baseURL: URL? {
        let typed = url.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? provider.defaultURL : URL(string: typed.hasSuffix("/") ? typed : typed + "/")
    }

    // A gateway may still serve a model under the old name.
    private var usesDefaultEndpoint: Bool { baseURL == provider.defaultURL }

    var completionLimitKey: String {
        provider.id == "openai" && usesDefaultEndpoint ? "max_completion_tokens" : "max_tokens"
    }

    func resolvingSavedModels() -> Self {
        var result = self
        if model.isEmpty { result.model = provider.defaultModel }
        if usesDefaultEndpoint, let old = provider.retiredDefault {
            if model == old { result.model = provider.defaultModel }
            if fastModel == old { result.fastModel = provider.defaultModel }
        }
        return result
    }

    /// What was filled in for a provider before, or its defaults.
    static func saved(_ p: CompanionProvider) -> CompanionConfig {
        let d = UserDefaults.standard
        return CompanionConfig(provider: p, key: Keychain.read("companion.key.\(p.id)") ?? "",
                               model: d.string(forKey: "companion.model.\(p.id)") ?? "",
                               url: d.string(forKey: "companion.url.\(p.id)") ?? "",
                               fastModel: d.string(forKey: "companion.fastModel.\(p.id)") ?? "").resolvingSavedModels()
    }

    /// Adds the service, or keeps the changes to one added before.
    func save() {
        guard provider.kind != .apple else { return }
        let d = UserDefaults.standard
        let id = provider.id
        if provider.isCustom { d.set(provider.title, forKey: "companion.name.\(id)") }
        d.set(model, forKey: "companion.model.\(id)")
        d.set(url, forKey: "companion.url.\(id)")
        if fastModel.isEmpty { d.removeObject(forKey: "companion.fastModel.\(id)") } else { d.set(fastModel, forKey: "companion.fastModel.\(id)") }
        if key.isEmpty { Keychain.delete("companion.key.\(id)") } else { Keychain.write("companion.key.\(id)", key) }
        let ids = CompanionProvider.added.map(\.id)
        if !ids.contains(id) { d.set(ids + [id], forKey: "companion.added") }
    }

    /// Forgets the service and its key. If it was answering, the device's own takes over.
    static func remove(_ p: CompanionProvider) {
        let d = UserDefaults.standard
        d.set(CompanionProvider.added.map(\.id).filter { $0 != p.id }, forKey: "companion.added")
        for k in ["model", "fastModel", "url", "name"] { d.removeObject(forKey: "companion.\(k).\(p.id)") }
        Keychain.delete("companion.key.\(p.id)")
        if d.string(forKey: "companion.provider") == p.id { d.removeObject(forKey: "companion.provider") }
    }

    /// The lighter model used for bulk fast-tier tasks (scene attribution, homophone polish, recap),
    /// or nil when the primary model is already lightweight or no pairing applies.
    var resolvedFastModel: String? {
        guard provider.kind != .apple else { return nil }
        let manual = fastModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !manual.isEmpty { return manual == model ? nil : manual }
        let lower = model.lowercased()
        // Already a lightweight/cheap model: keep as-is.
        if lower.contains("haiku") || lower.contains("mini") || lower.contains("nano")
            || lower.contains("flash") || lower.contains("turbo") || lower.contains("small")
            || lower.contains("instant") || lower.contains("lite") {
            return nil
        }
        if provider.id == "openrouter" {
            if lower.hasPrefix("anthropic/claude-") { return "anthropic/claude-haiku-4.5" }
            if lower.hasPrefix("openai/gpt-5") { return "openai/gpt-5.4-mini" }
            if lower.hasPrefix("openai/gpt-4o") { return "openai/gpt-4o-mini" }
            if lower.hasPrefix("google/gemini-2.5-pro") || lower.hasPrefix("google/gemini-pro") { return "google/gemini-2.5-flash" }
            if lower.hasPrefix("deepseek/deepseek-r1") { return "deepseek/deepseek-chat" }
            return nil
        }
        let candidate = provider.defaultFastModel
        return !candidate.isEmpty && candidate != model ? candidate : nil
    }

    /// Returns a copy routed to the lighter model when `fast` is requested and tier routing is on.
    func routed(fast: Bool) -> CompanionConfig {
        guard fast, CompanionUsage.tierRoutingEnabled, let lighter = resolvedFastModel else { return self }
        var copy = self
        copy.model = lighter
        return copy
    }

    /// Its key and address are in: enough to add it, and to list its models.
    var isConnected: Bool {
        switch provider.kind {
        case .apple: return Companion.appleAvailability == nil
        default:
            let typed = url.trimmingCharacters(in: .whitespaces)
            let reachable = typed.isEmpty ? provider.defaultURL != nil : URL(string: typed)?.scheme?.hasPrefix("http") == true
            return reachable && (!provider.needsKey || !key.isEmpty) && !provider.title.isEmpty
        }
    }

    /// Filled in enough to ask: connected, and a model chosen.
    var isReady: Bool { isConnected && (provider.kind == .apple || !model.isEmpty) }

    /// What goes in the request: the key typed in, or the one the service takes without one.
    var sentKey: String { key.isEmpty ? provider.defaultKey : key }

    /// "sk-ant-…3f9a": the saved key, shown without giving it away.
    var maskedKey: String {
        guard key.count > 8 else { return String(repeating: "•", count: key.count) }
        return String(key.prefix(key.hasPrefix("sk-") ? 3 : 0)) + "…" + String(key.suffix(4))
    }

    /// "Apple 智能 · 在这台 Mac 上", "DeepSeek · deepseek-chat": under each answer.
    var label: String {
        switch provider.kind {
        case .apple:
            #if os(macOS)
            String(localized: "Apple 智能 · 在这台 Mac 上")
            #else
            String(localized: "Apple 智能 · 在这台设备上")
            #endif
        default: "\(provider.title) · \(model)"
        }
    }
}

/// 测试一下: one short question, how long it took or what went wrong.
enum CompanionTest {
    static func run(_ config: CompanionConfig) async -> Result<TimeInterval, Error> {
        let start = Date()
        do {
            _ = try await Companion.answer(config, system: String(localized: "你是一个简短的助手。"), prompt: String(localized: "用一个词回答：天空通常是什么颜色？"))
            return .success(Date().timeIntervalSince(start))
        } catch {
            return .failure(error)
        }
    }
}

nonisolated enum CompanionError: LocalizedError, Sendable {
    case notReady
    case unavailable(String)
    case badKey
    case noCredit
    case budgetExceeded(String)
    case busy
    case status(Int, String?)
    case empty
    /// Reached, but no model to ask: the service listed none and none was typed.
    case noModel
    /// Endpoint/model explicitly rejected tool definitions; caller may downgrade once to plain text on the same endpoint.
    case toolsUnsupported(String?)

    var errorDescription: String? {
        switch self {
        case .notReady:
            #if os(macOS)
            String(localized: "尚未配置书伴服务，请在「设置 · 书伴」中添加服务商")
            #else
            String(localized: "尚未配置书伴服务，请在「我的 › 书伴」中添加服务商")
            #endif
        case .unavailable(let why): why
        case .badKey:
            #if os(macOS)
            String(localized: "密钥无效或已过期，请在「设置 · 书伴」中重新填写")
            #else
            String(localized: "密钥无效或已过期，请在「我的 › 书伴」中重新填写")
            #endif
        case .noCredit: String(localized: "账户余额不足，请检查服务商余额")
        case .budgetExceeded(let detail):
            #if os(macOS)
            String(localized: "已达到今日用量上限（\(detail)），已自动暂停。可在「设置 · 书伴」中调整。")
            #else
            String(localized: "已达到今日用量上限（\(detail)），已自动暂停。可在「我的 › 书伴」中调整。")
            #endif
        case .busy: String(localized: "请求过于频繁，请稍后再试")
        case .status(let code, let message): message.map { String(localized: "服务器返回错误（\(code)）：\($0)") } ?? String(localized: "服务器返回错误（\(code)）")
        case .empty: String(localized: "模型未返回内容，请调整提问方式后重试")
        case .noModel: String(localized: "未选择模型")
        case .toolsUnsupported(let detail): detail ?? String(localized: "当前模型不支持工具调用，已切换为纯文本方式")
        }
    }
}

/// Tracks real 30-day LLM token & Cloud TTS character usage, cache hit breakdown, source
/// attribution, and daily budget limits so BYOK costs stay transparent and bounded.
nonisolated enum CompanionUsage {
    enum Source: String, CaseIterable, Sendable {
        case drama
        case companion
        case polish
        case recap
        case podcast
        case other

        var title: String {
            switch self {
            case .drama: String(localized: "声剧角色识别")
            case .companion: String(localized: "书伴问答")
            case .polish: String(localized: "错字整理")
            case .recap: String(localized: "前情提要")
            case .podcast: String(localized: "播客")
            case .other: String(localized: "其他")
            }
        }
    }

    struct DayRecord: Codable, Sendable, Equatable, Identifiable {
        let date: String
        var cachedInput: Int = 0
        var missInput: Int = 0
        var output: Int = 0
        var requests: Int = 0
        var sources: [String: Int] = [:]
        var ttsChars: Int = 0
        var ttsSavedChars: Int = 0

        var id: String { date }
        var totalTokens: Int { cachedInput + missInput + output }
        var totalInput: Int { cachedInput + missInput }
        var cacheHitRate: Double? {
            totalInput > 0 ? Double(cachedInput) / Double(totalInput) : nil
        }
        var shortLabel: String {
            let parts = date.split(separator: "-")
            guard parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) else { return date }
            return "\(m)/\(d)"
        }
    }

    struct SourceShare: Sendable, Equatable {
        let source: Source
        let tokens: Int
        let share: Double
    }

    struct Snapshot30Days: Sendable, Equatable {
        let days: [DayRecord]
        let totalTokens: Int
        let cachedInputTokens: Int
        let missInputTokens: Int
        let outputTokens: Int
        let peakTokens: Int
        let peakIndex: Int
        let averageTokens: Double
        let sources: [SourceShare]
        let ttsChars: Int
        let ttsSavedChars: Int

        static let empty = Snapshot30Days(
            days: [],
            totalTokens: 0,
            cachedInputTokens: 0,
            missInputTokens: 0,
            outputTokens: 0,
            peakTokens: 0,
            peakIndex: 0,
            averageTokens: 0,
            sources: [],
            ttsChars: 0,
            ttsSavedChars: 0
        )

        var cacheHitRate: Double? {
            let totalIn = cachedInputTokens + missInputTokens
            return totalIn > 0 ? Double(cachedInputTokens) / Double(totalIn) : nil
        }
    }

    static let changed = Notification.Name("yuyue.companionUsageChanged")
    private static let lock = Mutex<[String: DayRecord]?>(nil)

    private enum Keys {
        static let ledger = "usage.days30.v1"
        static let tierRouting = "companion.cost.tierRouting"
        static let dailyTokenLimit = "companion.cost.dailyTokenLimit"
        static let dailyTtsCharLimit = "companion.cost.dailyTtsCharLimit"
        static let cloudSaveNarrator = "drama.cost.cloudSaveNarrator"
    }

    /// Route bulk fast-tier tasks (scene attribution, homophone polish, recap) to a lighter model. Default: on.
    static var tierRoutingEnabled: Bool {
        get { UserDefaults.standard.object(forKey: Keys.tierRouting) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Keys.tierRouting); notify() }
    }

    /// Daily token cap for paid cloud LLMs (0 = unlimited).
    static var dailyTokenLimit: Int {
        get { UserDefaults.standard.integer(forKey: Keys.dailyTokenLimit) }
        set { UserDefaults.standard.set(max(0, newValue), forKey: Keys.dailyTokenLimit); notify() }
    }

    /// Daily character cap for paid cloud TTS (0 = unlimited).
    static var dailyTtsCharLimit: Int {
        get { UserDefaults.standard.integer(forKey: Keys.dailyTtsCharLimit) }
        set { UserDefaults.standard.set(max(0, newValue), forKey: Keys.dailyTtsCharLimit); notify() }
    }

    /// Keep narrator on free local voice when casting cloud drama. Default: on.
    static var cloudSaveNarrator: Bool {
        get { UserDefaults.standard.object(forKey: Keys.cloudSaveNarrator) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Keys.cloudSaveNarrator); notify() }
    }

    private static func dateKey(_ date: Date = Date()) -> String {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 2026, c.month ?? 1, c.day ?? 1)
    }

    private static func last30DateKeys(now: Date = Date()) -> [String] {
        let cal = Calendar(identifier: .gregorian)
        let startOfToday = cal.startOfDay(for: now)
        return (-29 ... 0).compactMap { offset in
            cal.date(byAdding: .day, value: offset, to: startOfToday).map(dateKey)
        }
    }

    private static func loadLedgerLocked(_ cached: inout [String: DayRecord]?, from d: UserDefaults) -> [String: DayRecord] {
        if let existing = cached { return existing }
        guard let data = d.data(forKey: Keys.ledger),
              let arr = try? JSONDecoder().decode([DayRecord].self, from: data) else {
            cached = [:]
            return [:]
        }
        let map = Dictionary(uniqueKeysWithValues: arr.map { ($0.date, $0) })
        cached = map
        return map
    }

    private static func saveLedgerLocked(_ map: [String: DayRecord], cached: inout [String: DayRecord]?, to d: UserDefaults) {
        let keep = Set(last30DateKeys())
        let pruned = map.values.filter { keep.contains($0.date) }.sorted { $0.date < $1.date }
        cached = Dictionary(uniqueKeysWithValues: pruned.map { ($0.date, $0) })
        if let data = try? JSONEncoder().encode(pruned) {
            d.set(data, forKey: Keys.ledger)
        }
    }

    static func checkLlmBudget(paid: Bool) throws {
        guard paid else { return }
        let limit = dailyTokenLimit
        guard limit > 0 else { return }
        let today = dateKey()
        let used = lock.withLock { cached -> Int in
            let map = loadLedgerLocked(&cached, from: UserDefaults.standard)
            return map[today]?.totalTokens ?? 0
        }
        if used >= limit {
            throw CompanionError.budgetExceeded(formatCount(limit) + " token")
        }
    }

    static func recordLlm(input: Int, output: Int, cached: Int, paid: Bool, source: Source = .other) {
        guard paid, input > 0 || output > 0 || cached > 0 else { return }
        let today = dateKey()
        lock.withLock { store in
            let d = UserDefaults.standard
            var map = loadLedgerLocked(&store, from: d)
            var rec = map[today] ?? DayRecord(date: today)
            let c = max(0, cached)
            let m = max(0, input)
            let o = max(0, output)
            rec.cachedInput += c
            rec.missInput += m
            rec.output += o
            rec.requests += 1
            rec.sources[source.rawValue, default: 0] += c + m + o
            map[today] = rec
            saveLedgerLocked(map, cached: &store, to: d)
        }
        notify()
    }

    static func checkTtsBudget(chars: Int) throws {
        let limit = dailyTtsCharLimit
        guard limit > 0 else { return }
        let today = dateKey()
        let used = lock.withLock { cached -> Int in
            let map = loadLedgerLocked(&cached, from: UserDefaults.standard)
            return map[today]?.ttsChars ?? 0
        }
        if used + chars > limit {
            throw CloudVoice.Failure.budgetExceeded(formatCount(limit) + String(localized: "字"))
        }
    }

    static func recordTts(chars: Int, cached: Bool) {
        guard chars > 0 else { return }
        let today = dateKey()
        lock.withLock { store in
            let d = UserDefaults.standard
            var map = loadLedgerLocked(&store, from: d)
            var rec = map[today] ?? DayRecord(date: today)
            if cached {
                rec.ttsSavedChars += chars
            } else {
                rec.ttsChars += chars
            }
            map[today] = rec
            saveLedgerLocked(map, cached: &store, to: d)
        }
        notify()
    }

    static func snapshot30Days() -> Snapshot30Days {
        let keys = last30DateKeys()
        let map = lock.withLock { cached in loadLedgerLocked(&cached, from: UserDefaults.standard) }
        let days = keys.map { map[$0] ?? DayRecord(date: $0) }
        var total = 0, cached = 0, miss = 0, out = 0, tts = 0, ttsSaved = 0
        var peak = 0, peakIndex = max(0, days.count - 1)
        var sourceTotals: [Source: Int] = [:]
        for (i, day) in days.enumerated() {
            let t = day.totalTokens
            total += t
            cached += day.cachedInput
            miss += day.missInput
            out += day.output
            tts += day.ttsChars
            ttsSaved += day.ttsSavedChars
            if t > peak {
                peak = t
                peakIndex = i
            }
            for (k, v) in day.sources where v > 0 {
                let s = Source(rawValue: k) ?? .other
                sourceTotals[s, default: 0] += v
            }
        }
        let breakdown: [SourceShare] = total > 0
            ? sourceTotals.map { SourceShare(source: $0.key, tokens: $0.value, share: Double($0.value) / Double(total)) }
                .sorted { $0.tokens > $1.tokens }
            : []
        return Snapshot30Days(
            days: days,
            totalTokens: total,
            cachedInputTokens: cached,
            missInputTokens: miss,
            outputTokens: out,
            peakTokens: peak,
            peakIndex: peakIndex,
            averageTokens: Double(total) / Double(max(1, days.count)),
            sources: breakdown,
            ttsChars: tts,
            ttsSavedChars: ttsSaved
        )
    }

    static func formatCount(_ n: Int) -> String {
        if n >= 10_000 {
            let wan = Double(n) / 10_000.0
            if wan >= 100 { return String(format: "%.0f 万", wan) }
            let s = String(format: "%.1f", wan)
            return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + " 万"
        }
        if n >= 1_000 {
            let k = Double(n) / 1_000.0
            let s = String(format: "%.1f", k)
            return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + "K"
        }
        return "\(n)"
    }

    private static func notify() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }
}

enum Companion {
    enum AppleState: Equatable {
        case available
        case notEnabled(String)
        case downloading(String)
        case unsupported(String)

        var reason: String? {
            switch self {
            case .available: nil
            case .notEnabled(let why), .downloading(let why), .unsupported(let why): why
            }
        }
    }

    static var appleState: AppleState {
        #if targetEnvironment(simulator)
        return .unsupported(String(localized: "模拟器暂不支持 Apple 智能，可改用其他服务商密钥"))
        #else
        #if canImport(FoundationModels)
        if #available(macOS 26, iOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .available
            case .unavailable(.deviceNotEligible): return .unsupported(String(localized: "当前设备不支持 Apple 智能，可改用其他服务商密钥"))
            case .unavailable(.appleIntelligenceNotEnabled):
                #if os(macOS)
                return .notEnabled(String(localized: "Apple 智能尚未开启：系统设置 › Apple 智能"))
                #else
                return .notEnabled(String(localized: "Apple 智能尚未开启：设置 › Apple 智能"))
                #endif
            case .unavailable(.modelNotReady): return .downloading(String(localized: "Apple 智能正在下载模型，请稍后重试"))
            case .unavailable: return .unsupported(String(localized: "Apple 智能当前暂不可用"))
            }
        }
        #endif
        return .unsupported(String(localized: "需要 macOS 26 或 iOS 26 及以上系统才能使用 Apple 智能，可改用其他服务商密钥"))
        #endif
    }

    /// Why the model on this device can't answer, or nil when it can.
    static var appleAvailability: String? { appleState.reason }

    /// Whether this device & OS can run Apple Intelligence at all (false for `.unsupported`).
    static var isAppleSupported: Bool {
        if case .unsupported = appleState { return false }
        return true
    }

    /// One answer: `system` says how to behave, `prompt` carries the excerpts and the question.
    /// The language the companion answers in: the interface's. The prompts stay Chinese, and so
    /// do the markers in them (没读到, 接着问) that the replies are read back by.
    nonisolated static var replyLanguage: String {
        let tag = Bundle.main.preferredLocalizations.first ?? "zh-Hans"
        if tag.hasPrefix("en") { return "英文（English）" }
        if AppLanguage.isTraditional(tag: tag) { return "繁體中文" }
        return "简体中文"
    }

    /// `maxTokens`: how long the answer may be; 播客's script is longer than 书伴's answers.
    /// `cachePrefixLen`: UTF-8 byte length of the stable leading prefix in `prompt` (e.g. a book's cast block),
    /// marked for prompt caching where supported.
    /// `fast`: when true and tier routing is enabled, routes to the provider's lighter/cheaper model with
    /// automatic fallback to the primary model if the lighter model isn't available on the user's endpoint.
    static func answer(
        _ config: CompanionConfig,
        system: String,
        prompt: String,
        maxTokens: Int = 1024,
        cachePrefixLen: Int = 0,
        fast: Bool = false,
        source: CompanionUsage.Source = .other,
        onStream: (@Sendable (String) -> Void)? = nil,
        onUsage: (@Sendable (_ input: Int, _ output: Int, _ cached: Int, _ estimated: Bool) -> Void)? = nil
    ) async throws -> String {
        try CompanionUsage.checkLlmBudget(paid: config.provider.isPaidCloud)
        let effective = config.routed(fast: fast)
        do {
            return try await perform(effective, system: system, prompt: prompt, maxTokens: maxTokens, cachePrefixLen: cachePrefixLen, source: source, onStream: onStream, onUsage: onUsage)
        } catch CompanionError.status(let code, _) where effective.model != config.model && (code == 400 || code == 404) {
            return try await perform(config, system: system, prompt: prompt, maxTokens: maxTokens, cachePrefixLen: cachePrefixLen, source: source, onStream: onStream, onUsage: onUsage)
        }
    }

    private static func perform(
        _ config: CompanionConfig,
        system: String,
        prompt: String,
        maxTokens: Int,
        cachePrefixLen: Int,
        source: CompanionUsage.Source,
        onStream: (@Sendable (String) -> Void)?,
        onUsage: (@Sendable (_ input: Int, _ output: Int, _ cached: Int, _ estimated: Bool) -> Void)?
    ) async throws -> String {
        let text: String
        switch config.provider.kind {
        case .apple: text = try await apple(system: system, prompt: prompt, onStream: onStream, onUsage: onUsage)
        case .anthropic: text = try await claude(config, system: system, prompt: prompt, maxTokens: maxTokens, cachePrefixLen: cachePrefixLen, source: source, onStream: onStream, onUsage: onUsage)
        case .openAI: text = try await openAI(config, system: system, prompt: prompt, maxTokens: maxTokens, cachePrefixLen: cachePrefixLen, source: source, onStream: onStream, onUsage: onUsage)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CompanionError.empty }
        return trimmed
    }

    /// Splits `text` at UTF-8 byte offset `byteLen`, snapping cleanly to a valid character boundary.
    nonisolated static func splitUTF8Prefix(_ text: String, byteLen: Int) -> (prefix: String, suffix: String)? {
        guard byteLen > 0 else { return nil }
        let utf8 = text.utf8
        guard byteLen < utf8.count else { return nil }
        var idx = utf8.index(utf8.startIndex, offsetBy: byteLen)
        while idx > text.startIndex, idx.samePosition(in: text) == nil {
            idx = utf8.index(before: idx)
        }
        guard let splitAt = idx.samePosition(in: text), splitAt > text.startIndex, splitAt < text.endIndex else { return nil }
        return (String(text[..<splitAt]), String(text[splitAt...]))
    }

    nonisolated static func estimateTokens(_ text: String) -> Int {
        // Rough fallback when a provider omits `usage`: ~0.7 token per CJK char, ~0.3 per ASCII char.
        var cjk = 0, other = 0
        for s in text.unicodeScalars {
            if s.value >= 0x2E80 { cjk += 1 } else { other += 1 }
        }
        return max(1, Int(Double(cjk) * 0.72 + Double(other) * 0.28))
    }

    private static func apple(
        system: String,
        prompt: String,
        onStream: (@Sendable (String) -> Void)?,
        onUsage: (@Sendable (_ input: Int, _ output: Int, _ cached: Int, _ estimated: Bool) -> Void)?
    ) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26, iOS 26, *) {
            if let why = appleAvailability { throw CompanionError.unavailable(why) }
            let session = LanguageModelSession(instructions: system)
            if let onStream {
                var latest = ""
                for try await partial in session.streamResponse(to: prompt) {
                    latest = partial.content
                    if !latest.isEmpty { onStream(latest) }
                }
                if !latest.isEmpty {
                    onUsage?(estimateTokens(system + prompt), estimateTokens(latest), 0, true)
                    return latest
                }
            }
            let reply = try await session.respond(to: prompt).content
            onUsage?(estimateTokens(system + prompt), estimateTokens(reply), 0, true)
            return reply
        }
        #endif
        throw CompanionError.unavailable(appleAvailability ?? "")
    }

    private static func base(_ config: CompanionConfig) throws -> URL {
        guard let url = config.baseURL else { throw CompanionError.notReady }
        return url
    }

    private static func claude(
        _ config: CompanionConfig,
        system: String,
        prompt: String,
        maxTokens: Int,
        cachePrefixLen: Int,
        source: CompanionUsage.Source,
        onStream: (@Sendable (String) -> Void)?,
        onUsage: (@Sendable (_ input: Int, _ output: Int, _ cached: Int, _ estimated: Bool) -> Void)?
    ) async throws -> String {
        var r = URLRequest(url: try base(config).appending(path: "messages"), timeoutInterval: maxTokens > 1024 ? 240 : 90)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.setValue(config.sentKey, forHTTPHeaderField: "x-api-key")
        r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let long = maxTokens > 2048 || onStream != nil
        let useCache = cachePrefixLen > 0 || system.utf8.count >= 1024
        let systemPayload: Any = useCache
            ? [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]]
            : system
        let userContent: Any
        if let parts = splitUTF8Prefix(prompt, byteLen: cachePrefixLen) {
            userContent = [
                ["type": "text", "text": parts.prefix, "cache_control": ["type": "ephemeral"]],
                ["type": "text", "text": parts.suffix],
            ]
        } else {
            userContent = prompt
        }
        r.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": config.model, "max_tokens": maxTokens, "system": systemPayload,
            "messages": [["role": "user", "content": userContent]], "stream": long,
        ])
        // A long or live answer is streamed: the line stays busy and tokens appear as they arrive.
        if long {
            let streamed = try await stream(r, format: .anthropic, onStream: onStream)
            let reply = streamed.text
            var inTok = streamed.input, outTok = streamed.output
            let cachedTok = streamed.cached
            var estimated = false
            if inTok == 0 && outTok == 0 {
                inTok = estimateTokens(system + prompt)
                outTok = estimateTokens(reply)
                estimated = true
            }
            CompanionUsage.recordLlm(input: inTok, output: outTok, cached: cachedTok, paid: config.provider.isPaidCloud, source: source)
            onUsage?(inTok, outTok, cachedTok, estimated)
            return reply
        }
        let json = try await send(r)
        let blocks = json["content"] as? [[String: Any]] ?? []
        let reply = blocks.compactMap { $0["text"] as? String }.joined()
        if let u = json["usage"] as? [String: Any] {
            let inTok = (u["input_tokens"] as? Int ?? 0) + (u["cache_creation_input_tokens"] as? Int ?? 0)
            let outTok = u["output_tokens"] as? Int ?? 0
            let cachedTok = u["cache_read_input_tokens"] as? Int ?? 0
            CompanionUsage.recordLlm(input: inTok, output: outTok, cached: cachedTok, paid: config.provider.isPaidCloud, source: source)
            onUsage?(inTok, outTok, cachedTok, false)
        } else {
            let inTok = estimateTokens(system + prompt)
            let outTok = estimateTokens(reply)
            CompanionUsage.recordLlm(input: inTok, output: outTok, cached: 0, paid: config.provider.isPaidCloud, source: source)
            onUsage?(inTok, outTok, 0, true)
        }
        return reply
    }

    /// OpenAI, DeepSeek, Gemini (its OpenAI-shaped endpoint), Ollama and the rest.
    private static func openAI(
        _ config: CompanionConfig,
        system: String,
        prompt: String,
        maxTokens: Int,
        cachePrefixLen: Int,
        source: CompanionUsage.Source,
        onStream: (@Sendable (String) -> Void)?,
        onUsage: (@Sendable (_ input: Int, _ output: Int, _ cached: Int, _ estimated: Bool) -> Void)?
    ) async throws -> String {
        var r = URLRequest(url: try base(config).appending(path: "chat/completions"), timeoutInterval: maxTokens > 1024 ? 240 : 120)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.sentKey.isEmpty { r.setValue("Bearer \(config.sentKey)", forHTTPHeaderField: "Authorization") }
        let long = maxTokens > 2048 || onStream != nil
        let isOpenRouterClaude = config.provider.id == "openrouter" && config.model.lowercased().hasPrefix("anthropic/")
        let messages: [[String: Any]]
        if isOpenRouterClaude, let parts = splitUTF8Prefix(prompt, byteLen: cachePrefixLen) {
            messages = [
                ["role": "system", "content": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]]],
                ["role": "user", "content": [
                    ["type": "text", "text": parts.prefix, "cache_control": ["type": "ephemeral"]],
                    ["type": "text", "text": parts.suffix],
                ]],
            ]
        } else {
            messages = [["role": "system", "content": system], ["role": "user", "content": prompt]]
        }
        var payload: [String: Any] = [
            "model": config.model, "temperature": 0.3, config.completionLimitKey: maxTokens, "stream": long,
            "messages": messages,
        ]
        if long && ["openai", "deepseek", "openrouter", "dashscope", "moonshot"].contains(config.provider.id) {
            payload["stream_options"] = ["include_usage": true]
        }
        r.httpBody = try JSONSerialization.data(withJSONObject: payload)
        if long {
            let streamed = try await stream(r, format: .openAI, onStream: onStream)
            let reply = streamed.text
            var inTok = streamed.input, outTok = streamed.output
            let cachedTok = streamed.cached
            var estimated = false
            if inTok == 0 && outTok == 0 {
                inTok = estimateTokens(system + prompt)
                outTok = estimateTokens(reply)
                estimated = true
            }
            CompanionUsage.recordLlm(input: inTok, output: outTok, cached: cachedTok, paid: config.provider.isPaidCloud, source: source)
            onUsage?(inTok, outTok, cachedTok, estimated)
            return reply
        }
        let json = try await send(r)
        let choices = json["choices"] as? [[String: Any]] ?? []
        let reply = (choices.first?["message"] as? [String: Any])?["content"] as? String ?? ""
        if let u = json["usage"] as? [String: Any] {
            let parsed = Self.parseOpenAIUsage(u)
            CompanionUsage.recordLlm(input: parsed.input, output: parsed.output, cached: parsed.cached, paid: config.provider.isPaidCloud, source: source)
            onUsage?(parsed.input, parsed.output, parsed.cached, false)
        } else {
            let inTok = estimateTokens(system + prompt)
            let outTok = estimateTokens(reply)
            CompanionUsage.recordLlm(input: inTok, output: outTok, cached: 0, paid: config.provider.isPaidCloud, source: source)
            onUsage?(inTok, outTok, 0, true)
        }
        return reply
    }

    nonisolated private static func parseOpenAIUsage(_ u: [String: Any]) -> (input: Int, output: Int, cached: Int) {
        let prompt = u["prompt_tokens"] as? Int ?? u["input_tokens"] as? Int ?? 0
        let completion = u["completion_tokens"] as? Int ?? u["output_tokens"] as? Int ?? 0
        let details = u["prompt_tokens_details"] as? [String: Any]
        let cached = details?["cached_tokens"] as? Int
            ?? u["prompt_cache_hit_tokens"] as? Int
            ?? u["cache_read_input_tokens"] as? Int
            ?? 0
        return (max(0, prompt - cached), completion, cached)
    }

    /// The models the service lists (`GET …/models`, the same shape from Anthropic, OpenAI and the
    /// rest), for the 模型 menu. Ollama, LM Studio and magpie list what's there to use.
    static func models(_ config: CompanionConfig) async throws -> [String] {
        var r = URLRequest(url: try base(config).appending(path: "models"), timeoutInterval: 20)
        if config.provider.kind == .anthropic {
            r.setValue(config.sentKey, forHTTPHeaderField: "x-api-key")
            r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else if !config.sentKey.isEmpty {
            r.setValue("Bearer \(config.sentKey)", forHTTPHeaderField: "Authorization")
        }
        let raw = try await sendAny(r)
        let list: [[String: Any]]
        if let dict = raw as? [String: Any] {
            list = dict["data"] as? [[String: Any]] ?? dict["models"] as? [[String: Any]] ?? []
        } else if let array = raw as? [[String: Any]] {
            list = array
        } else if let strings = raw as? [String] {
            let cleaned = Array(Set(strings.map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }.filter { !$0.isEmpty })).sorted()
            if !cleaned.isEmpty { ModelNames.saveCached(cleaned, provider: config.provider.id) }
            return cleaned
        } else {
            list = []
        }
        var seen = Set<String>()
        let result = list.compactMap { ($0["id"] ?? $0["name"]) as? String }
            .map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        if !result.isEmpty {
            ModelNames.saveCached(result, provider: config.provider.id)
        }
        return result
    }

    private nonisolated enum StreamFormat: Sendable {
        case anthropic
        case openAI
    }

    /// A streamed answer (server-sent events), parsed off MainActor so SSE JSON decoding never stalls UI.
    @concurrent nonisolated private static func stream(
        _ request: URLRequest,
        format: StreamFormat,
        onStream: (@Sendable (String) -> Void)? = nil
    ) async throws -> (text: String, input: Int, output: Int, cached: Int) {
        var r = request
        r.timeoutInterval = 120
        let (bytes, response) = try await URLSession.shared.bytes(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(code) else {
            // Read what it says, and fail the way `send` would.
            var body = Data()
            for try await b in bytes { body.append(b) }
            try check(code, body)
            throw CompanionError.status(code, nil)
        }
        var out = ""
        var inTok = 0
        var outTok = 0
        var cachedTok = 0
        var rawLines: [String] = []
        var sawSSE = false
        var lastEmit = ContinuousClock.now - .seconds(1)
        var emittedLen = 0
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else {
                if !sawSSE, rawLines.count < 256 { rawLines.append(line) }
                continue
            }
            sawSSE = true
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let event = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { continue }
            let piece: String?
            switch format {
            case .anthropic:
                let kind = event["type"] as? String
                if kind == "message_start",
                   let msg = event["message"] as? [String: Any],
                   let u = msg["usage"] as? [String: Any] {
                    inTok = (u["input_tokens"] as? Int ?? 0) + (u["cache_creation_input_tokens"] as? Int ?? 0)
                    cachedTok = u["cache_read_input_tokens"] as? Int ?? 0
                } else if kind == "message_delta", let u = event["usage"] as? [String: Any] {
                    if let o = u["output_tokens"] as? Int { outTok = o }
                }
                piece = kind == "content_block_delta" ? (event["delta"] as? [String: Any])?["text"] as? String : nil
            case .openAI:
                if let u = event["usage"] as? [String: Any] {
                    let parsed = Self.parseOpenAIUsage(u)
                    if parsed.input > 0 { inTok = parsed.input }
                    if parsed.output > 0 { outTok = parsed.output }
                    if parsed.cached > 0 { cachedTok = parsed.cached }
                }
                piece = ((event["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any])?["content"] as? String
            }
            if let piece, !piece.isEmpty {
                out += piece
                if let onStream {
                    let now = ContinuousClock.now
                    if emittedLen == 0 || now - lastEmit >= .milliseconds(35) {
                        lastEmit = now
                        emittedLen = out.count
                        onStream(out)
                    }
                }
            }
        }
        // Fallback when a gateway ignores `stream: true` and returns a single JSON body.
        if out.isEmpty, !sawSSE, !rawLines.isEmpty,
           let json = (try? JSONSerialization.jsonObject(with: Data(rawLines.joined(separator: "\n").utf8))) as? [String: Any] {
            if let choices = json["choices"] as? [[String: Any]],
               let content = (choices.first?["message"] as? [String: Any])?["content"] as? String {
                out = content
            } else if let blocks = json["content"] as? [[String: Any]] {
                out = blocks.compactMap { $0["text"] as? String }.joined()
            }
        }
        if let onStream, out.count > emittedLen {
            onStream(out)
        }
        return (out, inTok, outTok, cachedTok)
    }

    private static func send(_ r: URLRequest) async throws -> [String: Any] {
        (try await sendAny(r)) as? [String: Any] ?? [:]
    }

    private static func sendAny(_ r: URLRequest) async throws -> Any {
        let (data, response) = try await URLSession.shared.data(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        try check(code, data)
        return (try? JSONSerialization.jsonObject(with: data)) ?? [:]
    }

    /// Throws what an error status means: a wrong key, no credit, busy.
    nonisolated private static func check(_ code: Int, _ data: Data) throws {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200 ..< 300).contains(code) else {
            let error = json["error"] as? [String: Any]
            let message = error?["message"] as? String ?? json["message"] as? String
            let errorCode = (error?["code"] as? String)?.lowercased()
            switch code {
            case 401, 403: throw CompanionError.badKey
            case 402: throw CompanionError.noCredit
            case 429 where errorCode == "insufficient_quota": throw CompanionError.noCredit
            case 429, 529: throw CompanionError.busy
            default: throw CompanionError.status(code, message)
            }
        }
    }

    static func message(for error: Error) -> String {
        switch error {
        case let e as CompanionError: e.errorDescription ?? String(localized: "请求未能完成，请稍后重试")
        case let e as URLError where e.code == .notConnectedToInternet: String(localized: "当前未连接网络，请联网后重试")
        case let e as URLError where e.code == .timedOut: String(localized: "请求超时，请稍后重试")
        case let e as URLError where e.code == .cannotFindHost || e.code == .cannotConnectToHost: String(localized: "无法连接服务器，请检查接口地址与网络")
        default: Library.userMessage(for: error, fallback: String(localized: "请求未能完成，请稍后重试"))
        }
    }

    // MARK: - Message-list & Tool-Calling Adapter (Book Companion)

    /// Records tool-calling capability per (provider, endpoint URL, model) so compatible endpoints
    /// are never judged blindly by brand and tool-unsupported models degrade cleanly to plain text
    /// on the exact same endpoint.
    enum CapabilityStore {
        private static let key = "companion.endpointToolCaps.v1"

        static func endpointKey(for config: CompanionConfig) -> String {
            let url = config.url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let base = url.isEmpty ? (config.provider.defaultURL?.absoluteString.lowercased() ?? "") : url
            return "\(config.provider.id)|\(base)|\(config.model.lowercased())"
        }

        static func capability(for config: CompanionConfig) -> CompanionCapability {
            // Apple Foundation Models & local gateways start on verified plain-text path unless known capable.
            if config.provider.kind == .apple { return .plainText }
            let k = endpointKey(for: config)
            if let dict = UserDefaults.standard.dictionary(forKey: key) as? [String: String],
               let stored = dict[k] {
                return stored == "tool" ? .toolCalling : .plainText
            }
            if config.provider.group == .local { return .plainText }
            // Verified tool-calling cloud protocols (Anthropic + OpenAI-compatible).
            return .toolCalling
        }

        static func markUnsupported(for config: CompanionConfig) {
            let k = endpointKey(for: config)
            var dict = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
            dict[k] = "plain"
            UserDefaults.standard.set(dict, forKey: key)
        }

        static func markSupported(for config: CompanionConfig) {
            let k = endpointKey(for: config)
            var dict = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
            dict[k] = "tool"
            UserDefaults.standard.set(dict, forKey: key)
        }
    }

    /// Injectable chat-turn transport for deterministic fake-provider tests.
    typealias ChatTurnTransport = @Sendable (
        _ config: CompanionConfig,
        _ messages: [CompanionChatMessage],
        _ tools: [CompanionToolSpec],
        _ maxTokens: Int,
        _ onStream: (@Sendable (String) -> Void)?
    ) async throws -> CompanionTurnStepResult

    static func chatTurn(
        _ config: CompanionConfig,
        messages: [CompanionChatMessage],
        tools: [CompanionToolSpec],
        maxTokens: Int = 1024,
        source: CompanionUsage.Source = .companion,
        idleTimeoutMs: UInt32? = nil,
        totalTimeoutMs: UInt32? = nil,
        transport: ChatTurnTransport? = nil,
        onStream: (@Sendable (String) -> Void)? = nil
    ) async throws -> CompanionTurnStepResult {
        try CompanionUsage.checkLlmBudget(paid: config.provider.isPaidCloud)
        if let transport {
            let step = try await transport(config, messages, tools, maxTokens, onStream)
            CompanionUsage.recordLlm(
                input: step.inputTokens,
                output: step.outputTokens,
                cached: step.cachedTokens,
                paid: config.provider.isPaidCloud,
                source: source
            )
            return step
        }

        let totalMs = UInt64(totalTimeoutMs ?? (config.provider.isPaidCloud ? 120_000 : 240_000))
        let idleMs = UInt64(idleTimeoutMs ?? (config.provider.isPaidCloud ? 30_000 : 90_000))
        let lastProgress = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let trackedStream: (@Sendable (String) -> Void)? = {
            guard onStream != nil || idleMs > 0 else { return nil }
            return { @Sendable chunk in
                if !chunk.isEmpty {
                    lastProgress.withLock { $0 = ContinuousClock.now }
                }
                onStream?(chunk)
            }
        }()

        return try await withThrowingTaskGroup(of: CompanionTurnStepResult.self) { group in
            group.addTask {
                switch config.provider.kind {
                case .apple:
                    let sys = messages.first(where: { $0.role == .system })?.content ?? ""
                    let combined = messages.filter { $0.role != .system }.map { msg -> String in
                        switch msg.role {
                        case .user: return msg.content
                        case .assistant: return "Assistant: \(msg.content)"
                        case .tool: return "[Tool \(msg.toolName ?? "")]: \(msg.content)"
                        case .system: return ""
                        }
                    }.joined(separator: "\n\n")
                    let reply = try await apple(system: sys, prompt: combined, onStream: trackedStream, onUsage: nil)
                    let inTok = estimateTokens(sys + combined)
                    let outTok = estimateTokens(reply)
                    return CompanionTurnStepResult(
                        text: reply, toolCalls: [], finishReason: "stop",
                        inputTokens: inTok, outputTokens: outTok, cachedTokens: 0, estimated: true
                    )
                case .anthropic:
                    return try await claudeChatTurn(config, messages: messages, tools: tools, maxTokens: maxTokens, source: source, onStream: trackedStream)
                case .openAI:
                    return try await openAIChatTurn(config, messages: messages, tools: tools, maxTokens: maxTokens, source: source, onStream: trackedStream)
                }
            }
            group.addTask {
                let start = ContinuousClock.now
                let totalDur = Duration.milliseconds(Int64(totalMs))
                let idleDur = Duration.milliseconds(Int64(idleMs))
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(500))
                    let now = ContinuousClock.now
                    if now - start >= totalDur {
                        throw URLError(.timedOut)
                    }
                    let last = lastProgress.withLock { $0 }
                    if now - last >= idleDur {
                        throw URLError(.timedOut)
                    }
                }
                throw CancellationError()
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
    }

    private static func openAIChatTurn(
        _ config: CompanionConfig,
        messages: [CompanionChatMessage],
        tools: [CompanionToolSpec],
        maxTokens: Int,
        source: CompanionUsage.Source,
        onStream: (@Sendable (String) -> Void)?
    ) async throws -> CompanionTurnStepResult {
        var r = URLRequest(url: try base(config).appending(path: "chat/completions"), timeoutInterval: 180)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.sentKey.isEmpty { r.setValue("Bearer \(config.sentKey)", forHTTPHeaderField: "Authorization") }

        let encodedMessages: [[String: Any]] = messages.map { msg in
            switch msg.role {
            case .system:
                return ["role": "system", "content": msg.content]
            case .user:
                return ["role": "user", "content": msg.content]
            case .assistant:
                var obj: [String: Any] = ["role": "assistant"]
                if !msg.content.isEmpty { obj["content"] = msg.content }
                else if !msg.toolCalls.isEmpty { obj["content"] = NSNull() }
                if !msg.toolCalls.isEmpty {
                    obj["tool_calls"] = msg.toolCalls.map { tc in
                        [
                            "id": tc.callID,
                            "type": "function",
                            "function": ["name": tc.name, "arguments": tc.argumentsJSON],
                        ] as [String: Any]
                    }
                }
                return obj
            case .tool:
                var obj: [String: Any] = ["role": "tool", "content": msg.content]
                if let cid = msg.toolCallID { obj["tool_call_id"] = cid }
                if let name = msg.toolName { obj["name"] = name }
                return obj
            }
        }

        let streaming = onStream != nil
        var payload: [String: Any] = [
            "model": config.model,
            "temperature": 0.3,
            config.completionLimitKey: maxTokens,
            "stream": streaming,
            "messages": encodedMessages,
        ]
        if !tools.isEmpty {
            payload["tools"] = tools.map { spec -> [String: Any] in
                let params = (try? JSONSerialization.jsonObject(with: Data(spec.parametersJson.utf8))) ?? ["type": "object", "properties": [:]]
                return [
                    "type": "function",
                    "function": [
                        "name": spec.name,
                        "description": spec.description,
                        "parameters": params,
                    ] as [String: Any],
                ]
            }
            payload["tool_choice"] = "auto"
        }
        if streaming && ["openai", "deepseek", "openrouter", "dashscope", "moonshot"].contains(config.provider.id) {
            payload["stream_options"] = ["include_usage": true]
        }
        r.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let promptTextForEstimate = messages.map(\.content).joined(separator: "\n")
        do {
            let acc = try await runStreamingOrJSON(r, expectOpenAI: true, onStream: onStream)
            var inTok = acc.inputTokens
            var outTok = acc.outputTokens
            let cachedTok = acc.cachedTokens
            var estimated = false
            if inTok == 0 && outTok == 0 {
                inTok = estimateTokens(promptTextForEstimate)
                outTok = estimateTokens(acc.text + acc.toolCalls.map(\.argumentsJSON).joined())
                estimated = true
            }
            CompanionUsage.recordLlm(input: inTok, output: outTok, cached: cachedTok, paid: config.provider.isPaidCloud, source: source)
            return CompanionTurnStepResult(
                text: acc.text,
                toolCalls: acc.toolCalls,
                finishReason: acc.finishReason,
                inputTokens: inTok,
                outputTokens: outTok,
                cachedTokens: cachedTok,
                estimated: estimated
            )
        } catch CompanionError.status(let code, let msg) where !tools.isEmpty && code == 501 {
            throw CompanionError.toolsUnsupported(msg)
        }
    }

    private static func claudeChatTurn(
        _ config: CompanionConfig,
        messages: [CompanionChatMessage],
        tools: [CompanionToolSpec],
        maxTokens: Int,
        source: CompanionUsage.Source,
        onStream: (@Sendable (String) -> Void)?
    ) async throws -> CompanionTurnStepResult {
        var r = URLRequest(url: try base(config).appending(path: "messages"), timeoutInterval: 180)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.setValue(config.sentKey, forHTTPHeaderField: "x-api-key")
        r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let sysText = messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
        var anthropicMessages: [[String: Any]] = []
        var pendingToolResults: [[String: Any]] = []

        func flushToolResults() {
            if !pendingToolResults.isEmpty {
                anthropicMessages.append(["role": "user", "content": pendingToolResults])
                pendingToolResults = []
            }
        }

        for msg in messages where msg.role != .system {
            switch msg.role {
            case .tool:
                pendingToolResults.append([
                    "type": "tool_result",
                    "tool_use_id": msg.toolCallID ?? "",
                    "content": msg.content,
                ])
            case .user:
                flushToolResults()
                anthropicMessages.append(["role": "user", "content": msg.content])
            case .assistant:
                flushToolResults()
                if msg.toolCalls.isEmpty {
                    anthropicMessages.append(["role": "assistant", "content": msg.content])
                } else {
                    var blocks: [[String: Any]] = []
                    if !msg.content.isEmpty {
                        blocks.append(["type": "text", "text": msg.content])
                    }
                    for tc in msg.toolCalls {
                        let inputObj = (try? JSONSerialization.jsonObject(with: Data(tc.argumentsJSON.utf8))) ?? [:]
                        blocks.append([
                            "type": "tool_use",
                            "id": tc.callID,
                            "name": tc.name,
                            "input": inputObj,
                        ])
                    }
                    anthropicMessages.append(["role": "assistant", "content": blocks])
                }
            case .system:
                break
            }
        }
        flushToolResults()

        let streaming = onStream != nil
        let systemPayload: Any = sysText.utf8.count >= 1024
            ? [["type": "text", "text": sysText, "cache_control": ["type": "ephemeral"]]]
            : sysText
        var payload: [String: Any] = [
            "model": config.model,
            "max_tokens": maxTokens,
            "system": systemPayload,
            "messages": anthropicMessages,
            "stream": streaming,
        ]
        if !tools.isEmpty {
            payload["tools"] = tools.map { spec -> [String: Any] in
                let schema = (try? JSONSerialization.jsonObject(with: Data(spec.parametersJson.utf8))) ?? ["type": "object", "properties": [:]]
                return [
                    "name": spec.name,
                    "description": spec.description,
                    "input_schema": schema,
                ]
            }
        }
        r.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let promptTextForEstimate = messages.map(\.content).joined(separator: "\n")
        do {
            let acc = try await runStreamingOrJSON(r, expectOpenAI: false, onStream: onStream)
            var inTok = acc.inputTokens
            var outTok = acc.outputTokens
            let cachedTok = acc.cachedTokens
            var estimated = false
            if inTok == 0 && outTok == 0 {
                inTok = estimateTokens(promptTextForEstimate)
                outTok = estimateTokens(acc.text + acc.toolCalls.map(\.argumentsJSON).joined())
                estimated = true
            }
            CompanionUsage.recordLlm(input: inTok, output: outTok, cached: cachedTok, paid: config.provider.isPaidCloud, source: source)
            return CompanionTurnStepResult(
                text: acc.text,
                toolCalls: acc.toolCalls,
                finishReason: acc.finishReason,
                inputTokens: inTok,
                outputTokens: outTok,
                cachedTokens: cachedTok,
                estimated: estimated
            )
        } catch CompanionError.status(let code, let msg) where !tools.isEmpty && code == 501 {
            throw CompanionError.toolsUnsupported(msg)
        }
    }

    private static func runStreamingOrJSON(
        _ request: URLRequest,
        expectOpenAI: Bool,
        onStream: (@Sendable (String) -> Void)?
    ) async throws -> CompanionTurnStepResult {
        if onStream == nil {
            let json = try await send(request)
            if expectOpenAI {
                var acc = CompanionOpenAISSEAccumulator()
                acc.ingestNonStreamingJSON(json)
                return acc.finalize()
            } else {
                var acc = CompanionAnthropicSSEAccumulator()
                acc.ingestNonStreamingJSON(json)
                return acc.finalize()
            }
        }
        var r = request
        r.timeoutInterval = 180
        let (bytes, response) = try await URLSession.shared.bytes(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(code) else {
            var body = Data()
            for try await b in bytes { body.append(b) }
            try check(code, body)
            throw CompanionError.status(code, nil)
        }

        var openAI = CompanionOpenAISSEAccumulator()
        var anthropic = CompanionAnthropicSSEAccumulator()
        var sawSSE = false
        var rawLines: [String] = []
        var lastEmit = ContinuousClock.now - .seconds(1)
        var emittedLen = 0

        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else {
                if !sawSSE, rawLines.count < 512 { rawLines.append(line) }
                continue
            }
            sawSSE = true
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let event = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { continue }
            let deltaText: String? = expectOpenAI ? openAI.ingest(event: event) : anthropic.ingest(event: event)
            if let deltaText, !deltaText.isEmpty, let onStream {
                let currentText = expectOpenAI ? openAI.text : anthropic.text
                let now = ContinuousClock.now
                if emittedLen == 0 || now - lastEmit >= .milliseconds(35) {
                    lastEmit = now
                    emittedLen = currentText.count
                    onStream(currentText)
                }
            }
        }

        if !sawSSE, !rawLines.isEmpty,
           let json = (try? JSONSerialization.jsonObject(with: Data(rawLines.joined(separator: "\n").utf8))) as? [String: Any] {
            if expectOpenAI { openAI.ingestNonStreamingJSON(json) }
            else { anthropic.ingestNonStreamingJSON(json) }
        }

        let result = expectOpenAI ? openAI.finalize() : anthropic.finalize()
        if let onStream, result.text.count > emittedLen {
            onStream(result.text)
        }
        return result
    }
}

/// A completed tool call assembled from streaming or non-streaming model output.
nonisolated struct CompanionToolCall: Equatable, Sendable {
    let callID: String
    let name: String
    let argumentsJSON: String
}

/// Message in a Book Companion multi-turn/tool conversation.
nonisolated struct CompanionChatMessage: Equatable, Sendable {
    enum Role: String, Sendable { case system, user, assistant, tool }
    let role: Role
    var content: String
    var toolCalls: [CompanionToolCall] = []
    var toolCallID: String? = nil
    var toolName: String? = nil
}

/// Unified output of one model call (either final text, tool calls, or both).
nonisolated struct CompanionTurnStepResult: Equatable, Sendable {
    let text: String
    let toolCalls: [CompanionToolCall]
    let finishReason: String?
    let inputTokens: Int
    let outputTokens: Int
    let cachedTokens: Int
    let estimated: Bool
}

/// Stateful OpenAI-compatible SSE accumulator supporting chunked partial JSON tool arguments.
nonisolated struct CompanionOpenAISSEAccumulator: Sendable {
    private struct PartialCall: Sendable {
        var id: String = ""
        var name: String = ""
        var arguments: String = ""
    }

    private(set) var text: String = ""
    private var callsByIndex: [Int: PartialCall] = [:]
    private(set) var finishReason: String?
    private(set) var inputTokens: Int = 0
    private(set) var outputTokens: Int = 0
    private(set) var cachedTokens: Int = 0

    @discardableResult
    mutating func ingest(event: [String: Any]) -> String? {
        if let u = event["usage"] as? [String: Any] {
            let prompt = u["prompt_tokens"] as? Int ?? u["input_tokens"] as? Int ?? 0
            let completion = u["completion_tokens"] as? Int ?? u["output_tokens"] as? Int ?? 0
            let details = u["prompt_tokens_details"] as? [String: Any]
            let cached = details?["cached_tokens"] as? Int
                ?? u["prompt_cache_hit_tokens"] as? Int
                ?? u["cache_read_input_tokens"] as? Int
                ?? 0
            if prompt > 0 { inputTokens = max(0, prompt - cached) }
            if completion > 0 { outputTokens = completion }
            if cached > 0 { cachedTokens = cached }
        }
        guard let choice = (event["choices"] as? [[String: Any]])?.first else { return nil }
        if let fr = choice["finish_reason"] as? String { finishReason = fr }
        guard let delta = choice["delta"] as? [String: Any] else { return nil }

        if let toolDeltas = delta["tool_calls"] as? [[String: Any]] {
            for td in toolDeltas {
                let idx = td["index"] as? Int ?? 0
                var partial = callsByIndex[idx] ?? PartialCall()
                if let id = td["id"] as? String, !id.isEmpty { partial.id = id }
                if let fn = td["function"] as? [String: Any] {
                    if let name = fn["name"] as? String, !name.isEmpty { partial.name += name }
                    if let args = fn["arguments"] as? String { partial.arguments += args }
                }
                callsByIndex[idx] = partial
            }
        }
        if let piece = delta["content"] as? String, !piece.isEmpty {
            text += piece
            return piece
        }
        return nil
    }

    mutating func ingestNonStreamingJSON(_ json: [String: Any]) {
        if let u = json["usage"] as? [String: Any] {
            let prompt = u["prompt_tokens"] as? Int ?? u["input_tokens"] as? Int ?? 0
            let completion = u["completion_tokens"] as? Int ?? u["output_tokens"] as? Int ?? 0
            let details = u["prompt_tokens_details"] as? [String: Any]
            let cached = details?["cached_tokens"] as? Int
                ?? u["prompt_cache_hit_tokens"] as? Int
                ?? u["cache_read_input_tokens"] as? Int
                ?? 0
            inputTokens = max(0, prompt - cached)
            outputTokens = completion
            cachedTokens = cached
        }
        guard let choice = (json["choices"] as? [[String: Any]])?.first else { return }
        finishReason = choice["finish_reason"] as? String
        if let msg = choice["message"] as? [String: Any] {
            if let c = msg["content"] as? String { text = c }
            if let tcs = msg["tool_calls"] as? [[String: Any]] {
                for (idx, tc) in tcs.enumerated() {
                    let id = tc["id"] as? String ?? "call_\(idx)"
                    let fn = tc["function"] as? [String: Any]
                    let name = fn?["name"] as? String ?? ""
                    let args = fn?["arguments"] as? String ?? "{}"
                    callsByIndex[idx] = PartialCall(id: id, name: name, arguments: args)
                }
            }
        }
    }

    func finalize() -> CompanionTurnStepResult {
        let calls: [CompanionToolCall] = callsByIndex.keys.sorted().compactMap { idx in
            guard let p = callsByIndex[idx], !p.name.isEmpty else { return nil }
            let id = p.id.isEmpty ? "call_\(idx)" : p.id
            let args = p.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            return CompanionToolCall(callID: id, name: p.name, argumentsJSON: args.isEmpty ? "{}" : args)
        }
        return CompanionTurnStepResult(
            text: text,
            toolCalls: calls,
            finishReason: finishReason,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cachedTokens: cachedTokens,
            estimated: false
        )
    }
}

/// Stateful Anthropic Messages SSE accumulator supporting chunked `input_json_delta` tool calls.
nonisolated struct CompanionAnthropicSSEAccumulator: Sendable {
    private struct ToolBlock: Sendable {
        var id: String
        var name: String
        var json: String
    }

    private(set) var text: String = ""
    private var toolBlocks: [Int: ToolBlock] = [:]
    private(set) var finishReason: String?
    private(set) var inputTokens: Int = 0
    private(set) var outputTokens: Int = 0
    private(set) var cachedTokens: Int = 0

    @discardableResult
    mutating func ingest(event: [String: Any]) -> String? {
        let kind = event["type"] as? String
        switch kind {
        case "message_start":
            if let msg = event["message"] as? [String: Any], let u = msg["usage"] as? [String: Any] {
                inputTokens = (u["input_tokens"] as? Int ?? 0) + (u["cache_creation_input_tokens"] as? Int ?? 0)
                cachedTokens = u["cache_read_input_tokens"] as? Int ?? 0
            }
        case "content_block_start":
            if let idx = event["index"] as? Int,
               let block = event["content_block"] as? [String: Any],
               block["type"] as? String == "tool_use" {
                let id = block["id"] as? String ?? "tool_\(idx)"
                let name = block["name"] as? String ?? ""
                var initial = ""
                if let inp = block["input"] as? [String: Any], !inp.isEmpty,
                   let data = try? JSONSerialization.data(withJSONObject: inp),
                   let str = String(data: data, encoding: .utf8) {
                    initial = str
                }
                toolBlocks[idx] = ToolBlock(id: id, name: name, json: initial)
            }
        case "content_block_delta":
            if let delta = event["delta"] as? [String: Any] {
                let dtype = delta["type"] as? String
                if dtype == "text_delta", let piece = delta["text"] as? String, !piece.isEmpty {
                    text += piece
                    return piece
                }
                if dtype == "input_json_delta",
                   let idx = event["index"] as? Int,
                   let partial = delta["partial_json"] as? String,
                   var tb = toolBlocks[idx] {
                    tb.json += partial
                    toolBlocks[idx] = tb
                }
            }
        case "message_delta":
            if let delta = event["delta"] as? [String: Any], let sr = delta["stop_reason"] as? String {
                finishReason = sr
            }
            if let u = event["usage"] as? [String: Any], let o = u["output_tokens"] as? Int {
                outputTokens = o
            }
        default:
            break
        }
        return nil
    }

    mutating func ingestNonStreamingJSON(_ json: [String: Any]) {
        if let u = json["usage"] as? [String: Any] {
            inputTokens = (u["input_tokens"] as? Int ?? 0) + (u["cache_creation_input_tokens"] as? Int ?? 0)
            outputTokens = u["output_tokens"] as? Int ?? 0
            cachedTokens = u["cache_read_input_tokens"] as? Int ?? 0
        }
        finishReason = json["stop_reason"] as? String
        if let blocks = json["content"] as? [[String: Any]] {
            for (idx, block) in blocks.enumerated() {
                let btype = block["type"] as? String
                if btype == "text", let t = block["text"] as? String {
                    text += t
                } else if btype == "tool_use" {
                    let id = block["id"] as? String ?? "tool_\(idx)"
                    let name = block["name"] as? String ?? ""
                    let argsStr: String
                    if let inp = block["input"], JSONSerialization.isValidJSONObject(inp),
                       let data = try? JSONSerialization.data(withJSONObject: inp),
                       let str = String(data: data, encoding: .utf8) {
                        argsStr = str
                    } else {
                        argsStr = "{}"
                    }
                    toolBlocks[idx] = ToolBlock(id: id, name: name, json: argsStr)
                }
            }
        }
    }

    func finalize() -> CompanionTurnStepResult {
        let calls: [CompanionToolCall] = toolBlocks.keys.sorted().compactMap { idx in
            guard let tb = toolBlocks[idx], !tb.name.isEmpty else { return nil }
            let args = tb.json.trimmingCharacters(in: .whitespacesAndNewlines)
            return CompanionToolCall(callID: tb.id, name: tb.name, argumentsJSON: args.isEmpty ? "{}" : args)
        }
        return CompanionTurnStepResult(
            text: text,
            toolCalls: calls,
            finishReason: finishReason,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cachedTokens: cachedTokens,
            estimated: false
        )
    }
}
