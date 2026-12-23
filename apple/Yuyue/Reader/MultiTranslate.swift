import SwiftUI
import YuyueCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 多引擎翻译本地偏好与凭据存储（引擎列表与自定义规则通过 Rust Core CRDT 同步；密钥仅保留在本机）。
enum TranslatePrefs {
    static let aiModeKey = "translate.aiMode"
    static let bilingualEngineKey = "translate.bilingualEngine"

    enum AiMode: String, CaseIterable, Hashable {
        case onDemand
        case auto
        case off

        var title: String {
            switch self {
            case .onDemand: String(localized: "按需点击")
            case .auto: String(localized: "自动并发")
            case .off: String(localized: "关闭")
            }
        }
    }

    static var aiMode: AiMode {
        UserDefaults.standard.string(forKey: aiModeKey).flatMap(AiMode.init(rawValue:)) ?? .onDemand
    }

    static var bilingualEngine: String {
        get { UserDefaults.standard.string(forKey: bilingualEngineKey) ?? "auto" }
        set {
            UserDefaults.standard.set(newValue, forKey: bilingualEngineKey)
            NotificationCenter.default.post(name: .translateSettingsChanged, object: nil)
        }
    }

    private static func keyStorageName(for providerID: String) -> String {
        "translate.cred.\(providerID).key"
    }

    private static func secretStorageName(for providerID: String) -> String {
        "translate.cred.\(providerID).secret"
    }

    private static func readSecret(storageKey: String) -> String {
        if let stored = Keychain.read(storageKey) {
            if UserDefaults.standard.object(forKey: storageKey) != nil {
                UserDefaults.standard.removeObject(forKey: storageKey)
            }
            return stored
        }
        if let legacy = UserDefaults.standard.string(forKey: storageKey) {
            let trimmed = legacy.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                Keychain.write(storageKey, trimmed)
                if Keychain.read(storageKey) == trimmed {
                    UserDefaults.standard.removeObject(forKey: storageKey)
                }
                return trimmed
            } else {
                UserDefaults.standard.removeObject(forKey: storageKey)
            }
        }
        return ""
    }

    private static func writeSecret(_ value: String, storageKey: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.removeObject(forKey: storageKey)
        if trimmed.isEmpty {
            Keychain.delete(storageKey)
        } else {
            Keychain.write(storageKey, trimmed)
        }
    }

    static func apiKey(for providerID: String) -> String {
        readSecret(storageKey: keyStorageName(for: providerID))
    }

    static func setApiKey(_ value: String, for providerID: String) {
        writeSecret(value, storageKey: keyStorageName(for: providerID))
    }

    static func apiSecret(for providerID: String) -> String {
        readSecret(storageKey: secretStorageName(for: providerID))
    }

    static func setApiSecret(_ value: String, for providerID: String) {
        writeSecret(value, storageKey: secretStorageName(for: providerID))
    }

    static func deleteCredentials(for providerID: String) {
        let keyName = keyStorageName(for: providerID)
        let secretName = secretStorageName(for: providerID)
        Keychain.delete(keyName)
        Keychain.delete(secretName)
        UserDefaults.standard.removeObject(forKey: keyName)
        UserDefaults.standard.removeObject(forKey: secretName)
    }

    static func credentials(for providerID: String, bearerToken: String = "") -> TranslateCredentials {
        TranslateCredentials(
            apiKey: apiKey(for: providerID),
            apiSecret: apiSecret(for: providerID),
            bearerToken: bearerToken
        )
    }

    static func copyToClipboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

extension Notification.Name {
    static let translateSettingsChanged = Notification.Name("yuyue.translateSettingsChanged")
}

/// 翻译引擎品牌圆点样式（清透浅底品牌色标）。
struct TranslateBrandOrb: View {
    enum Source: Equatable {
        case provider(TranslateProviderKind)
        case companionAI
    }

    let source: Source
    var size: CGFloat = 20
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let (glyph, sfSymbol, tint): (String?, String?, Color) = switch source {
        case .provider(.microsoftEdge): ("M", nil, Color(hex: "#008373"))
        case .provider(.googleFree): ("G", nil, Color(hex: "#4285F4"))
        case .provider(.bilibiliTranslate): ("B", nil, Color(hex: "#FB7299"))
        case .provider(.myMemory): ("MM", nil, Color(hex: "#0D9488"))
        case .provider(.lingva): ("L", nil, Color(hex: "#6366F1"))
        case .provider(.zhipuFree): ("智", nil, Color(hex: "#2563EB"))
        case .provider(.siliconFlowFree): ("硅", nil, Color(hex: "#7C3AED"))
        case .provider(.xiaomiMimo): ("米", nil, Color(hex: "#FF6900"))
        case .provider(.tencentTmt): ("腾", nil, Color(hex: "#006EFF"))
        case .provider(.volcengineMt): ("火", nil, Color(hex: "#EA580C"))
        case .provider(.baiduFanyi): ("百", nil, Color(hex: "#2932E1"))
        case .provider(.deepLFree): ("D", nil, dark ? Color(hex: "#60A5FA") : Color(hex: "#0F2B46"))
        case .provider(.customHttp): ("{}", nil, Color(hex: "#059669"))
        case .companionAI: (nil, "sparkle", Color(hex: "#7C3AED"))
        }

        ZStack {
            Circle()
                .fill(tint.opacity(dark ? 0.22 : 0.12))
            Circle()
                .strokeBorder(tint.opacity(dark ? 0.36 : 0.22), lineWidth: 0.6)
            if let sfSymbol {
                Image(systemName: sfSymbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(tint)
            } else if let glyph {
                Text(glyph)
                    .font(.system(size: glyph.count > 1 ? size * 0.36 : size * 0.48, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint)
                    .lineLimit(1)
            }
        }
        .frame(width: size, height: size)
    }
}

/// 分级免费 / 限时免费 / 免费额度标识胶囊（由 Rust Core 结构化 `TranslatePricingTier` 驱动）。
struct TranslatePricingBadge: View {
    let info: TranslatePricingInfo
    var compact: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let tint: Color = switch info.tier {
        case .freeNoKey, .officialFree: YYColor.ok
        case .limitedFree: dark ? Color(hex: "#F59E0B") : Color(hex: "#D97706")
        case .freeQuota: dark ? Color(hex: "#60A5FA") : Color(hex: "#2563EB")
        case .custom: YYColor.t2
        }
        Text(compact ? info.shortBadge : info.badge)
            .font(.yy(size: compact ? 9.5 : 10, weight: .medium))
            .foregroundStyle(tint)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, compact ? 5.5 : 6.5)
            .padding(.vertical, compact ? 1.5 : 2)
            .background(tint.opacity(dark ? 0.20 : 0.11), in: .capsule)
    }
}

/// 目标语言偏好读取与自动互译解析辅助（跨端同步设置 `settings/translate_prefs`）。
enum TranslateLanguageHelper {
    static var uiChinese: Bool {
        (Bundle.main.preferredLocalizations.first ?? "zh").hasPrefix("zh")
    }

    static var uiTraditional: Bool {
        AppLanguage.running == .zhHant
    }

    static func loadPrefs(core: YuyueCore) -> TranslateLanguagePrefs {
        if let prefs = try? core.translateLanguagePrefs(uiChinese: uiChinese, uiTraditional: uiTraditional) {
            return prefs
        }
        let primary = uiChinese ? (uiTraditional ? "zh-Hant" : "zh-Hans") : "en"
        let secondary = uiChinese ? "en" : (uiTraditional ? "zh-Hant" : "zh-Hans")
        return TranslateLanguagePrefs(primaryTarget: primary, secondaryTarget: secondary)
    }

    static func resolveTarget(core: YuyueCore, text: String, bookLang: String?) -> String {
        let prefs = loadPrefs(core: core)
        return translateResolveTargetLang(
            text: text,
            bookLang: bookLang,
            primaryTarget: prefs.primaryTarget,
            secondaryTarget: prefs.secondaryTarget
        )
    }

    static func label(for code: String, in languages: [TranslateLanguageOption]) -> String {
        if code == "auto" { return String(localized: "自动检测") }
        let lower = code.lowercased()
        if let exact = languages.first(where: { $0.code.lowercased() == lower }) {
            return exact.nativeName
        }
        if lower == "zh" || lower == "zh-cn" || lower == "zh-sg" {
            return languages.first(where: { $0.code == "zh-Hans" })?.nativeName ?? "简体中文"
        }
        if lower == "zh-tw" || lower == "zh-hk" || lower == "zh-mo" {
            return languages.first(where: { $0.code == "zh-Hant" })?.nativeName ?? "繁體中文"
        }
        let prefix = lower.split(separator: "-").first.map(String.init) ?? lower
        return languages.first(where: { $0.code.lowercased() == prefix })?.nativeName ?? code
    }
}

/// 单引擎翻译返回结构。
struct TranslateSingleOutcome: Sendable {
    let ok: Bool
    let translations: [String]
    let detectedLang: String?
    let phonetic: String?
    let dict: [TranslateDictSense]
    let latencyMs: Int
    let errorMessage: String?
}

/// 跨引擎 HTTP 执行器（缓存 Microsoft Edge JWT，不阻塞主线程）。
actor TranslateHttpClient {
    static let shared = TranslateHttpClient()

    private var edgeToken: String?
    private var edgeTokenExpiry: Date?
    private var edgeTokenTask: Task<String, Error>?

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 18
        return URLSession(configuration: cfg)
    }()

    private func fetchEdgeToken(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let token = edgeToken, let exp = edgeTokenExpiry, exp > Date() {
            return token
        }
        if !forceRefresh, let inflight = edgeTokenTask {
            return try await inflight.value
        }
        let task = Task<String, Error> {
            let spec = translateEdgeAuthRequest()
            guard let url = URL(string: spec.url) else {
                throw URLError(.badURL)
            }
            var req = URLRequest(url: url)
            req.httpMethod = spec.method
            for h in spec.headers { req.setValue(h.value, forHTTPHeaderField: h.name) }
            let (data, resp) = try await Self.session.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let raw = String(decoding: data, as: UTF8.self)
            guard (200 ..< 300).contains(status), !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NSError(domain: "TranslateEdgeAuth", code: status, userInfo: [NSLocalizedDescriptionKey: "HTTP \(status)"])
            }
            let finalURL = resp.url?.absoluteString ?? spec.url
            return try translateParseEdgeAuthResponse(body: raw, finalUrl: finalURL)
        }
        edgeTokenTask = task
        do {
            let sessionToken = try await task.value
            edgeToken = sessionToken
            edgeTokenExpiry = Date().addingTimeInterval(3000)
            edgeTokenTask = nil
            return sessionToken
        } catch {
            edgeTokenTask = nil
            throw error
        }
    }

    func execute(
        provider: TranslateProviderConfig,
        credentials: TranslateCredentials,
        texts: [String],
        sourceLang: String,
        targetLang: String
    ) async -> TranslateSingleOutcome {
        let start = ContinuousClock.now
        let result = await executeOnce(
            provider: provider,
            credentials: credentials,
            texts: texts,
            sourceLang: sourceLang,
            targetLang: targetLang,
            forceRefreshToken: false
        )
        if !result.ok, provider.kind == .microsoftEdge, result.retriableAuth {
            let retried = await executeOnce(
                provider: provider,
                credentials: credentials,
                texts: texts,
                sourceLang: sourceLang,
                targetLang: targetLang,
                forceRefreshToken: true
            )
            return retried.outcome(since: start)
        }
        return result.outcome(since: start)
    }

    private struct RawAttempt {
        let ok: Bool
        let parsed: TranslateParseResult?
        let errorMessage: String?
        let retriableAuth: Bool

        func outcome(since start: ContinuousClock.Instant) -> TranslateSingleOutcome {
            let dur = start.duration(to: ContinuousClock.now)
            let ms = Int(dur.components.seconds * 1000) + Int(dur.components.attoseconds / 1_000_000_000_000_000)
            return TranslateSingleOutcome(
                ok: ok,
                translations: parsed?.translations ?? [],
                detectedLang: parsed?.detectedLang,
                phonetic: parsed?.phonetic,
                dict: parsed?.dict ?? [],
                latencyMs: max(1, ms),
                errorMessage: errorMessage
            )
        }
    }

    private func executeOnce(
        provider: TranslateProviderConfig,
        credentials: TranslateCredentials,
        texts: [String],
        sourceLang: String,
        targetLang: String,
        forceRefreshToken: Bool
    ) async -> RawAttempt {
        var creds = credentials
        if provider.kind == .microsoftEdge {
            do {
                let token = try await fetchEdgeToken(forceRefresh: forceRefreshToken)
                creds = TranslateCredentials(apiKey: creds.apiKey, apiSecret: creds.apiSecret, bearerToken: token)
            } catch {
                return RawAttempt(ok: false, parsed: nil, errorMessage: String(localized: "连接微软翻译服务失败，请检查网络后重试"), retriableAuth: false)
            }
        }

        let spec: TranslateHttpRequest
        do {
            spec = try translateBuildRequest(
                provider: provider,
                credentials: creds,
                texts: texts,
                sourceLang: sourceLang,
                targetLang: targetLang,
                timestampSecs: Int64(Date().timeIntervalSince1970)
            )
        } catch {
            return RawAttempt(ok: false, parsed: nil, errorMessage: await Library.message(for: error), retriableAuth: false)
        }

        guard let url = URL(string: spec.url) else {
            return RawAttempt(ok: false, parsed: nil, errorMessage: String(localized: "无效的服务地址"), retriableAuth: false)
        }
        var req = URLRequest(url: url)
        req.httpMethod = spec.method
        for h in spec.headers {
            // URLSession sets Host automatically; skip explicit Host header unless needed.
            if h.name.caseInsensitiveCompare("Host") == .orderedSame { continue }
            req.setValue(h.value, forHTTPHeaderField: h.name)
        }
        if !spec.body.isEmpty {
            req.httpBody = Data(spec.body.utf8)
        }

        do {
            let (data, resp) = try await Self.session.data(for: req)
            let status = UInt16(clamping: (resp as? HTTPURLResponse)?.statusCode ?? 0)
            let body = String(decoding: data, as: UTF8.self)
            let parsed = translateParseResponse(
                kind: provider.kind,
                resultJsonPath: provider.resultJsonPath,
                statusCode: status,
                body: body,
                expectedCount: UInt32(texts.count)
            )
            if parsed.ok {
                return RawAttempt(ok: true, parsed: parsed, errorMessage: nil, retriableAuth: false)
            }
            let retriable = parsed.errorKind == .authFailed
            return RawAttempt(ok: false, parsed: parsed, errorMessage: Self.formatError(parsed, status: status), retriableAuth: retriable)
        } catch is CancellationError {
            return RawAttempt(ok: false, parsed: nil, errorMessage: nil, retriableAuth: false)
        } catch let urlError as URLError {
            let msg: String = switch urlError.code {
            case .notConnectedToInternet: String(localized: "当前未连接网络，请联网后重试")
            case .timedOut, .networkConnectionLost: String(localized: "翻译请求超时或网络中断，请稍后重试")
            default: String(localized: "无法连接翻译服务，请检查网络或服务地址后重试")
            }
            return RawAttempt(ok: false, parsed: nil, errorMessage: msg, retriableAuth: false)
        } catch {
            return RawAttempt(ok: false, parsed: nil, errorMessage: String(localized: "翻译请求失败，请稍后重试"), retriableAuth: false)
        }
    }

    nonisolated static func formatError(_ parsed: TranslateParseResult, status: UInt16) -> String {
        let base: String = switch parsed.errorKind {
        case .authFailed: String(localized: "身份验证失败，请检查密钥是否正确")
        case .rateLimited: String(localized: "请求过于频繁，请稍后重试")
        case .quotaExceeded: String(localized: "免费额度或账户配额已用尽")
        case .unsupportedLanguage: String(localized: "当前引擎不支持此语言方向")
        case .badRequest: String(localized: "请求参数或规则模板有误")
        case .serverError: String(localized: "翻译服务端暂时不可用")
        case .invalidResponse: String(localized: "返回格式解析失败")
        case .httpStatus, nil: String(localized: "翻译请求失败（状态码 \(status)）")
        }
        if let raw = parsed.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return "\(base)：\(raw)"
        }
        return base
    }

    nonisolated static func supportsNativeBatch(_ kind: TranslateProviderKind) -> Bool {
        switch kind {
        // Only true structured-array batch APIs belong here. `microsoftEdge` uses Bing Web v3
        // (`ttranslatev3`), which concatenates lines into a single URL-encoded `text` parameter
        // with a strict character limit and an LLM backend that may alter line breaks.
        case .tencentTmt, .volcengineMt, .deepLFree: true
        case .microsoftEdge, .googleFree, .bilibiliTranslate, .myMemory, .lingva, .zhipuFree, .siliconFlowFree, .xiaomiMimo, .baiduFanyi, .customHttp: false
        }
    }
}

/// 整页双语对照 / 整句翻译的免费多引擎调度与自动回退链。
@MainActor
enum MultiEngineTranslator {
    static func translateBatch(
        provider: TranslateProviderConfig,
        texts: [String],
        targetLang: String,
        onBatch: (([String?]) -> Void)? = nil
    ) async -> (texts: [String?], error: String?) {
        guard !texts.isEmpty else { return ([], nil) }
        let creds = TranslatePrefs.credentials(for: provider.id)
        if TranslateHttpClient.supportsNativeBatch(provider.kind) {
            var out = [String?](repeating: nil, count: texts.count)
            var lastErr: String?
            let maxBatchItems = 12
            let maxBatchChars = 1800
            var offset = 0
            while offset < texts.count {
                if Task.isCancelled { break }
                var end = offset
                var charCount = 0
                while end < texts.count, end - offset < maxBatchItems {
                    let len = texts[end].count
                    if end > offset, charCount + len > maxBatchChars { break }
                    charCount += len
                    end += 1
                }
                let slice = Array(texts[offset ..< end])
                let res = await TranslateHttpClient.shared.execute(
                    provider: provider,
                    credentials: creds,
                    texts: slice,
                    sourceLang: "auto",
                    targetLang: targetLang
                )
                if res.ok {
                    var wrote = false
                    for (i, tr) in res.translations.enumerated() where offset + i < out.count {
                        if !tr.isEmpty {
                            out[offset + i] = tr
                            wrote = true
                        }
                    }
                    if wrote { onBatch?(out) }
                } else {
                    lastErr = res.errorMessage
                    break
                }
                offset = end
            }
            return (out, lastErr)
        } else {
            var out = [String?](repeating: nil, count: texts.count)
            var lastErr: String?
            let concurrency = 4
            var offset = 0
            while offset < texts.count {
                if Task.isCancelled { break }
                let end = min(offset + concurrency, texts.count)
                let range = offset ..< end
                let slice = Array(texts[range])
                let results = await withTaskGroup(of: (Int, TranslateSingleOutcome).self) { group in
                    for (localIdx, text) in slice.enumerated() {
                        group.addTask {
                            let res = await TranslateHttpClient.shared.execute(
                                provider: provider,
                                credentials: creds,
                                texts: [text],
                                sourceLang: "auto",
                                targetLang: targetLang
                            )
                            return (localIdx, res)
                        }
                    }
                    var collected: [(Int, TranslateSingleOutcome)] = []
                    for await pair in group { collected.append(pair) }
                    return collected
                }
                var anyOk = false
                for (localIdx, res) in results {
                    if res.ok, let first = res.translations.first, !first.isEmpty {
                        out[offset + localIdx] = first
                        anyOk = true
                    } else if lastErr == nil {
                        lastErr = res.errorMessage
                    }
                }
                if !anyOk { break }
                onBatch?(out)
                offset = end
            }
            return (out, lastErr)
        }
    }

    static func enabledProviders(core: YuyueCore) -> [TranslateProviderConfig] {
        ((try? core.translateProviders()) ?? []).filter(\.enabled)
    }

    static func bilingualEngineOptions(core: YuyueCore) -> [(id: String, name: String, orb: TranslateBrandOrb.Source?)] {
        var list: [(String, String, TranslateBrandOrb.Source?)] = [
            ("auto", String(localized: "自动选择（免费优先）"), nil),
        ]
        for p in enabledProviders(core: core) {
            list.append((p.id, p.name, .provider(p.kind)))
        }
        if CompanionConfig.current.isReady {
            list.append(("companion_ai", String(localized: "书伴 AI（\(CompanionConfig.current.provider.title)）"), .companionAI))
        }
        return list
    }

    static func cacheSuffix(for engineID: String) -> String {
        let cleaned = engineID.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        return cleaned.isEmpty || cleaned == "auto" ? "" : "-\(cleaned)"
    }
}

// MARK: - Multi-Engine Floating Card (macOS) & Sheet (iOS)

struct MultiTranslateRequest: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let bookLanguage: String?
}

struct TranslateEngineItem: Identifiable {
    enum State {
        case loading
        case done(text: String, phonetic: String?, dict: [TranslateDictSense], latencyMs: Int)
        case failed(String)
        case idleAI
    }

    let id: String
    let name: String
    let orb: TranslateBrandOrb.Source
    let provider: TranslateProviderConfig?
    var state: State
    var collapsed: Bool = false
}

struct MultiTranslateView: View {
    let core: YuyueCore
    let initialText: String
    let bookLanguage: String?
    let isPhone: Bool
    var onSpeak: ((String) -> Void)? = nil
    var onSaveThought: ((String) -> Void)? = nil
    var onSaveVocab: ((String, String) -> Void)? = nil
    var onOpenSettings: (() -> Void)? = nil
    let onClose: () -> Void
    @Binding var pinned: Bool

    @State private var sourceText: String = ""
    @State private var sourceLang: String = "auto"
    @State private var detectedSourceLang: String? = nil
    @State private var targetMode: String = "auto"
    @State private var resolvedTargetLang: String = "zh-Hans"
    @State private var languages: [TranslateLanguageOption] = translateSupportedLanguages()
    @State private var items: [TranslateEngineItem] = []
    @State private var dictEntry: DictEntry?
    @State private var dictKept: Bool = false
    @State private var copiedFeedback: String?
    @State private var runGeneration = 0

    private var primaryTranslation: String? {
        for item in items {
            if case .done(let text, _, _, _) = item.state, !text.isEmpty {
                return text
            }
        }
        return nil
    }

    private func autoTarget(for text: String) -> String {
        TranslateLanguageHelper.resolveTarget(core: core, text: text, bookLang: bookLanguage)
    }

    private func syncLanguageRouting(for text: String) {
        if targetMode == "auto" {
            resolvedTargetLang = autoTarget(for: text)
        } else {
            resolvedTargetLang = targetMode
        }
        if sourceLang == "auto" {
            let det = translateDetectSourceLang(text: text)
            detectedSourceLang = det == "auto" ? nil : det
        } else {
            detectedSourceLang = nil
        }
    }

    private var sourcePickerTitle: String {
        if sourceLang == "auto" {
            if let det = detectedSourceLang, det != "auto" {
                return String(localized: "自动 · \(TranslateLanguageHelper.label(for: det, in: languages))")
            }
            return String(localized: "自动检测")
        }
        return TranslateLanguageHelper.label(for: sourceLang, in: languages)
    }

    private var targetPickerTitle: String {
        let label = TranslateLanguageHelper.label(for: resolvedTargetLang, in: languages)
        if targetMode == "auto" {
            return String(localized: "自动 · \(label)")
        }
        return label
    }

    private var canSwapLanguages: Bool {
        let src = sourceLang == "auto" ? (detectedSourceLang ?? translateDetectSourceLang(text: sourceText)) : sourceLang
        return src != "auto" && src != resolvedTargetLang
    }

    private func swapLanguages() {
        let currentSrc = sourceLang == "auto" ? (detectedSourceLang ?? translateDetectSourceLang(text: sourceText)) : sourceLang
        let currentDst = resolvedTargetLang
        guard currentSrc != "auto", currentSrc != currentDst else { return }
        sourceLang = currentDst
        targetMode = currentSrc
        resolvedTargetLang = currentSrc
        detectedSourceLang = nil
        triggerTranslate()
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(YYColor.line).frame(height: 0.5)
            sourceEditorBar
            Rectangle().fill(YYColor.line).frame(height: 0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let dictEntry {
                        localDictBanner(dictEntry)
                        Rectangle().fill(YYColor.line).frame(height: 0.5)
                    }
                    if items.isEmpty {
                        VStack(spacing: 8) {
                            Text("未启用任何翻译引擎")
                                .font(.yy(size: 13))
                                .foregroundStyle(YYColor.t2)
                            if let onOpenSettings {
                                Button("前往设置开启") { onOpenSettings() }
                                    .font(.yy(size: 12, weight: .medium))
                                    .foregroundStyle(YYColor.t1)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(YYColor.inset, in: Capsule())
                                    .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    } else {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 {
                                Rectangle().fill(YYColor.line).frame(height: 0.5)
                            }
                            engineSection(item, index: idx)
                        }
                    }
                }
            }
            .frame(maxHeight: isPhone ? .infinity : 380)
            Rectangle().fill(YYColor.line).frame(height: 0.5)
            footerToolbar
        }
        .background(YYColor.card.ignoresSafeArea())
        .onAppear {
            languages = translateSupportedLanguages()
            sourceText = initialText.trimmingCharacters(in: .whitespacesAndNewlines)
            sourceLang = "auto"
            targetMode = "auto"
            syncLanguageRouting(for: sourceText)
            triggerTranslate()
        }
        .onChange(of: initialText) { _, newVal in
            let next = newVal.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !next.isEmpty, next != sourceText else { return }
            sourceText = next
            sourceLang = "auto"
            targetMode = "auto"
            syncLanguageRouting(for: next)
            triggerTranslate()
        }
        .onReceive(NotificationCenter.default.publisher(for: .translateSettingsChanged)) { _ in
            syncLanguageRouting(for: sourceText)
            triggerTranslate()
        }
    }

    private var headerBar: some View {
        let autoResolvedLabel = TranslateLanguageHelper.label(for: autoTarget(for: sourceText), in: languages)
        return HStack(spacing: 6) {
            #if os(macOS)
            let srcEntries: [YYPaperDropdownEntry] = [
                .option(id: "src-auto", title: String(localized: "自动检测"), detail: String(localized: "智能识别"), selected: sourceLang == "auto") {
                    sourceLang = "auto"
                    syncLanguageRouting(for: sourceText)
                    triggerTranslate()
                },
                .divider(id: "src-div"),
            ] + languages.map { lang in
                .option(id: "src-\(lang.code)", title: lang.nativeName, detail: lang.code.uppercased(), selected: sourceLang == lang.code) {
                    sourceLang = lang.code
                    detectedSourceLang = nil
                    triggerTranslate()
                }
            }
            YYPaperDropdown(entries: srcEntries, align: .leading, minWidth: 168) {
                HStack(spacing: 4) {
                    Text(sourcePickerTitle)
                        .font(.yy(size: 11.5, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(YYColor.inset, in: .capsule)
            }
            .fixedSize()
            .help(String(localized: "源语言"))
            #else
            Menu {
                Picker(String(localized: "源语言"), selection: Binding<String>(
                    get: { sourceLang },
                    set: { code in
                        sourceLang = code
                        if code == "auto" {
                            syncLanguageRouting(for: sourceText)
                        } else {
                            detectedSourceLang = nil
                        }
                        triggerTranslate()
                    }
                )) {
                    Text("自动检测").tag("auto")
                    Divider()
                    ForEach(languages, id: \.code) { lang in
                        Text(lang.nativeName).tag(lang.code)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 4) {
                    Text(sourcePickerTitle)
                        .font(.yy(size: 11.5, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(YYColor.inset, in: .capsule)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(String(localized: "源语言"))
            #endif

            Button(action: swapLanguages) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(canSwapLanguages ? YYColor.t2 : YYColor.t3.opacity(0.45))
                    .frame(width: 24, height: 24)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!canSwapLanguages)
            .help(String(localized: "互换源语言与目标语言"))

            #if os(macOS)
            let dstEntries: [YYPaperDropdownEntry] = [
                .option(id: "dst-auto", title: String(localized: "自动选择"), detail: autoResolvedLabel, selected: targetMode == "auto") {
                    targetMode = "auto"
                    syncLanguageRouting(for: sourceText)
                    triggerTranslate()
                },
                .divider(id: "dst-div"),
            ] + languages.map { lang in
                .option(id: "dst-\(lang.code)", title: lang.nativeName, detail: lang.code.uppercased(), selected: targetMode == lang.code) {
                    targetMode = lang.code
                    resolvedTargetLang = lang.code
                    triggerTranslate()
                }
            }
            YYPaperDropdown(entries: dstEntries, align: .leading, minWidth: 168) {
                HStack(spacing: 4) {
                    Text(targetPickerTitle)
                        .font(.yy(size: 11.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(YYColor.inset, in: .capsule)
            }
            .fixedSize()
            .help(String(localized: "目标语言"))
            #else
            Menu {
                let autoTitle = String(localized: "自动选择（\(autoResolvedLabel)）")
                Picker(String(localized: "目标语言"), selection: Binding<String>(
                    get: { targetMode },
                    set: { code in
                        targetMode = code
                        if code == "auto" {
                            syncLanguageRouting(for: sourceText)
                        } else {
                            resolvedTargetLang = code
                        }
                        triggerTranslate()
                    }
                )) {
                    Text(autoTitle).tag("auto")
                    Divider()
                    ForEach(languages, id: \.code) { lang in
                        Text(lang.nativeName).tag(lang.code)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 4) {
                    Text(targetPickerTitle)
                        .font(.yy(size: 11.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(YYColor.inset, in: .capsule)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(String(localized: "目标语言"))
            #endif

            Spacer(minLength: 4)

            if let copiedFeedback {
                Text(copiedFeedback)
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t2)
                    .transition(.opacity)
            }

            if !isPhone {
                Button { pinned.toggle() } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(pinned ? YYColor.t1 : YYColor.t2)
                        .frame(width: 26, height: 26)
                        .background(pinned ? YYColor.inset : .clear, in: .circle)
                }
                .buttonStyle(.plain)
                .help(pinned ? String(localized: "取消固定") : String(localized: "固定窗口"))
            }

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(YYColor.t2)
                    .frame(width: 26, height: 26)
                    .background(YYColor.inset, in: .circle)
            }
            .buttonStyle(YYPressStyle(scale: 0.94))
            .help(String(localized: "关闭"))
        }
        .padding(.horizontal, isPhone ? 16 : 13)
        .padding(.top, isPhone ? YYUI.sheetGrabberTop : 9)
        .padding(.bottom, isPhone ? 10 : 9)
    }

    private var sourceEditorBar: some View {
        HStack(alignment: .top, spacing: 8) {
            TextField("输入或编辑要翻译的内容…", text: $sourceText, axis: .vertical)
                .font(.yy(size: 13))
                .foregroundStyle(YYColor.t2)
                .lineLimit(1 ... 4)
                .textFieldStyle(.plain)
                .onSubmit { triggerTranslate() }

            VStack(spacing: 6) {
                if let onSpeak, !sourceText.isEmpty, sourceText.count <= 160 {
                    Button { onSpeak(sourceText) } label: {
                        Image(systemName: "speaker.wave.2")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: 24, height: 24)
                            .background(YYColor.inset, in: .circle)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "朗读原文"))
                }
                Button { triggerTranslate() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: 24, height: 24)
                        .background(YYColor.inset, in: .circle)
                }
                .buttonStyle(.plain)
                .help(String(localized: "重新翻译"))
            }
        }
        .padding(.horizontal, isPhone ? 16 : 13)
        .padding(.vertical, isPhone ? 10 : 9)
    }

    private func localDictBanner(_ entry: DictEntry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "book.closed")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(YYTint.standard.accent)
                Text(entry.headword)
                    .font(.yy(size: 13.5, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                Text(entry.dictionary)
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                Spacer()
                if let onSaveVocab {
                    Button {
                        onSaveVocab(entry.headword, entry.summary)
                        dictKept = true
                        flashFeedback(String(localized: "已加入生词本"))
                    } label: {
                        Image(systemName: dictKept ? "star.fill" : "star")
                            .font(.system(size: 12))
                            .foregroundStyle(dictKept ? Color(hex: "#F59E0B") : YYColor.t2)
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(entry.summary)
                .font(.yy(size: 12.5))
                .foregroundStyle(YYColor.t1)
                .lineLimit(3)
                .textSelection(.enabled)
        }
        .padding(.horizontal, isPhone ? 16 : 13)
        .padding(.vertical, isPhone ? 10 : 9)
        .background(YYColor.inset.opacity(0.45))
    }

    private func engineSection(_ item: TranslateEngineItem, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                TranslateBrandOrb(source: item.orb, size: 20)
                Text(item.name)
                    .font(.yy(size: 12, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                if let prov = item.provider {
                    TranslatePricingBadge(info: translateProviderPricing(kind: prov.kind), compact: true)
                }
                if case .done(_, _, _, let ms) = item.state {
                    Text("\(ms) ms")
                        .font(.yy(size: 10).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                }
                Spacer(minLength: 4)
                if case .done(let tr, _, _, _) = item.state {
                    Button {
                        TranslatePrefs.copyToClipboard(tr)
                        flashFeedback(String(localized: "已复制"))
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "复制此条译文"))
                }
                Button {
                    withAnimation(YYMotion.quick) {
                        if items.indices.contains(index) { items[index].collapsed.toggle() }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                        .rotationEffect(.degrees(item.collapsed ? -90 : 0))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }

            if !item.collapsed {
                switch item.state {
                case .loading:
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("翻译中…").font(.yy(size: 12)).foregroundStyle(YYColor.t3)
                    }
                case .done(let text, let phonetic, let dict, _):
                    VStack(alignment: .leading, spacing: 5) {
                        if let phonetic, !phonetic.isEmpty {
                            Text("/\(phonetic)/")
                                .font(.yy(size: 11))
                                .foregroundStyle(YYColor.t3)
                        }
                        Text(text)
                            .font(.yy(size: 13.5))
                            .foregroundStyle(YYColor.t1)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        if !dict.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(dict.prefix(3).enumerated()), id: \.offset) { _, sense in
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        if !sense.pos.isEmpty {
                                            Text(sense.pos)
                                                .font(.yy(size: 10.5, weight: .medium))
                                                .foregroundStyle(YYColor.t3)
                                        }
                                        Text(sense.terms.joined(separator: "；"))
                                            .font(.yy(size: 11.5))
                                            .foregroundStyle(YYColor.t2)
                                            .lineLimit(2)
                                    }
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                case .failed(let msg):
                    HStack(spacing: 8) {
                        Text(msg)
                            .font(.yy(size: 11.5))
                            .foregroundStyle(YYColor.danger)
                            .lineLimit(2)
                        Spacer()
                        Button { retryItem(at: index) } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(YYColor.t2)
                                .frame(width: 24, height: 24)
                                .background(YYColor.inset, in: .circle)
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "重试"))
                    }
                case .idleAI:
                    Button { runCompanionAI(at: index) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkle")
                                .font(.system(size: 11))
                                .foregroundStyle(Color(hex: "#7C3AED"))
                            Text("点击调用书伴 AI 精翻")
                                .font(.yy(size: 12, weight: .medium))
                                .foregroundStyle(YYColor.t2)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(YYColor.inset, in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, isPhone ? 16 : 13)
        .padding(.vertical, isPhone ? 12 : 10)
    }

    /// 底部极简纯图标操作栏（不使用重黑胶囊按钮）。
    private var footerToolbar: some View {
        HStack(spacing: 14) {
            Button {
                if let tr = primaryTranslation {
                    TranslatePrefs.copyToClipboard(tr)
                    flashFeedback(String(localized: "已复制主译文"))
                }
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(primaryTranslation == nil ? YYColor.t3 : YYColor.t1)
                    .frame(width: 30, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(primaryTranslation == nil)
            .help(String(localized: "复制主译文"))

            if let onSaveThought {
                Button {
                    if let tr = primaryTranslation {
                        onSaveThought(tr)
                        flashFeedback(String(localized: "已记入想法"))
                    }
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(primaryTranslation == nil ? YYColor.t3 : YYColor.t1)
                        .frame(width: 30, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(primaryTranslation == nil)
                .help(String(localized: "存为想法"))
            }

            if let onSaveVocab {
                Button {
                    let word = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let meaning = primaryTranslation ?? dictEntry?.summary ?? ""
                    guard !word.isEmpty else { return }
                    onSaveVocab(word, meaning)
                    dictKept = true
                    flashFeedback(String(localized: "已加入生词本"))
                } label: {
                    Image(systemName: dictKept ? "star.fill" : "star")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(dictKept ? Color(hex: "#F59E0B") : YYColor.t1)
                        .frame(width: 30, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(String(localized: "加入生词本"))
            }

            Spacer()

            if let onOpenSettings {
                Button(action: onOpenSettings) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(String(localized: "翻译引擎设置"))
            }
        }
        .padding(.horizontal, isPhone ? 16 : 12)
        .padding(.top, isPhone ? 8 : 6)
        .padding(.bottom, isPhone ? 12 : 6)
    }

    private func flashFeedback(_ text: String) {
        withAnimation(YYMotion.quick) { copiedFeedback = text }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(YYMotion.quick) { if copiedFeedback == text { copiedFeedback = nil } }
        }
    }

    private func triggerTranslate() {
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        runGeneration += 1
        let gen = runGeneration

        // 1. Local MDict hit for short words/phrases.
        dictKept = false
        if trimmed.count <= 48 && trimmed.split(whereSeparator: \.isWhitespace).count <= 2 {
            let cleaned = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "“”\"'‘’,.;:!?()"))
            dictEntry = (try? core.lookUp(word: cleaned)) ?? nil
            if let hw = dictEntry?.headword {
                let words = (try? core.words()) ?? []
                dictKept = words.contains { $0.word.caseInsensitiveCompare(hw) == .orderedSame && !$0.known }
            }
        } else {
            dictEntry = nil
        }

        // 2. Build concurrent engine rows.
        let enabled = MultiEngineTranslator.enabledProviders(core: core)
        var nextItems: [TranslateEngineItem] = enabled.map { p in
            TranslateEngineItem(id: p.id, name: p.name, orb: .provider(p.kind), provider: p, state: .loading)
        }
        let aiMode = TranslatePrefs.aiMode
        let companionReady = CompanionConfig.current.isReady
        if companionReady && aiMode != .off {
            nextItems.append(TranslateEngineItem(
                id: "__companion_ai",
                name: String(localized: "书伴 AI · \(CompanionConfig.current.provider.title)"),
                orb: .companionAI,
                provider: nil,
                state: aiMode == .auto ? .loading : .idleAI
            ))
        }
        items = nextItems

        // 3. Fire every enabled HTTP engine concurrently.
        syncLanguageRouting(for: trimmed)
        let source = sourceLang
        let target = resolvedTargetLang
        for provider in enabled {
            let creds = TranslatePrefs.credentials(for: provider.id)
            Task {
                let res = await TranslateHttpClient.shared.execute(
                    provider: provider,
                    credentials: creds,
                    texts: [trimmed],
                    sourceLang: source,
                    targetLang: target
                )
                guard gen == runGeneration else { return }
                if res.ok, source == "auto", let det = res.detectedLang, !det.isEmpty, det != "auto" {
                    detectedSourceLang = det
                }
                if let idx = items.firstIndex(where: { $0.id == provider.id }) {
                    if res.ok, let tr = res.translations.first {
                        items[idx].state = .done(text: tr, phonetic: res.phonetic, dict: res.dict, latencyMs: res.latencyMs)
                    } else {
                        items[idx].state = .failed(res.errorMessage ?? String(localized: "翻译失败"))
                    }
                }
            }
        }

        // 4. Auto-fire Companion AI if configured to `.auto`.
        if companionReady && aiMode == .auto,
           let aiIdx = items.firstIndex(where: { $0.id == "__companion_ai" })
        {
            runCompanionAI(at: aiIdx)
        }
    }

    private func retryItem(at index: Int) {
        guard items.indices.contains(index) else { return }
        let item = items[index]
        if item.id == "__companion_ai" {
            runCompanionAI(at: index)
            return
        }
        guard let provider = item.provider else { return }
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let gen = runGeneration
        let source = sourceLang
        let target = resolvedTargetLang
        items[index].state = .loading
        let creds = TranslatePrefs.credentials(for: provider.id)
        Task {
            let res = await TranslateHttpClient.shared.execute(
                provider: provider,
                credentials: creds,
                texts: [trimmed],
                sourceLang: source,
                targetLang: target
            )
            guard gen == runGeneration, let idx = items.firstIndex(where: { $0.id == provider.id }) else { return }
            if res.ok, source == "auto", let det = res.detectedLang, !det.isEmpty, det != "auto" {
                detectedSourceLang = det
            }
            if res.ok, let tr = res.translations.first {
                items[idx].state = .done(text: tr, phonetic: res.phonetic, dict: res.dict, latencyMs: res.latencyMs)
            } else {
                items[idx].state = .failed(res.errorMessage ?? String(localized: "翻译失败"))
            }
        }
    }

    private func runCompanionAI(at index: Int) {
        guard items.indices.contains(index) else { return }
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let cfg = CompanionConfig.current
        guard cfg.isReady else { return }
        let gen = runGeneration
        let targetName = TranslateLanguageHelper.label(for: resolvedTargetLang, in: languages)
        let sourceClause = sourceLang == "auto" ? "" : " from \(TranslateLanguageHelper.label(for: sourceLang, in: languages))"
        items[index].state = .loading
        let start = ContinuousClock.now
        Task {
            do {
                let sys = "Translate the following excerpt\(sourceClause) naturally and accurately into \(targetName). Output only the translation."
                let raw = try await Companion.answer(cfg, system: sys, prompt: trimmed, maxTokens: 1024, fast: true, source: .companion)
                let cleaned = BookCompanion.stripThinking(raw).visible.trimmingCharacters(in: .whitespacesAndNewlines)
                guard gen == runGeneration, let idx = items.firstIndex(where: { $0.id == "__companion_ai" }) else { return }
                let dur = start.duration(to: ContinuousClock.now)
                let ms = Int(dur.components.seconds * 1000) + Int(dur.components.attoseconds / 1_000_000_000_000_000)
                items[idx].state = .done(text: cleaned, phonetic: nil, dict: [], latencyMs: max(1, ms))
            } catch {
                guard gen == runGeneration, let idx = items.firstIndex(where: { $0.id == "__companion_ai" }) else { return }
                items[idx].state = .failed(Companion.message(for: error))
            }
        }
    }
}

// MARK: - Settings UI (macOS + iOS)

/// Typed connectivity check state for translation providers (never parsed back from UI strings).
enum TranslatePingState: Equatable {
    case idle
    case busy
    case ok(Int)
    case failed(String)
}

extension TranslateProviderConfig: @retroactive Identifiable {}

private func translateKindIsFreeLLM(_ kind: TranslateProviderKind) -> Bool {
    kind == .zhipuFree || kind == .siliconFlowFree || kind == .xiaomiMimo
}

private func translateKindHasModel(_ kind: TranslateProviderKind) -> Bool {
    kind == .bilibiliTranslate || translateKindIsFreeLLM(kind)
}

func translateProviderSubtitle(_ p: TranslateProviderConfig) -> String {
    let pricing = translateProviderPricing(kind: p.kind)
    let hasKey = !TranslatePrefs.apiKey(for: p.id).isEmpty
    switch p.kind {
    case .microsoftEdge:
        return p.endpoint.isEmpty ? pricing.detail : p.endpoint
    case .googleFree:
        return p.endpoint.isEmpty ? pricing.detail : p.endpoint
    case .bilibiliTranslate:
        let model = p.bodyTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if !model.isEmpty {
            return String(localized: "\(pricing.badge) · \(model)")
        }
        return p.endpoint.isEmpty ? pricing.detail : p.endpoint
    case .myMemory:
        return hasKey ? String(localized: "已填邮箱 · 每日 5 万字免费") : pricing.detail
    case .lingva:
        return p.endpoint.isEmpty ? "https://lingva.ml" : p.endpoint
    case .zhipuFree, .siliconFlowFree, .xiaomiMimo:
        let model = p.bodyTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? pricing.defaultModel
            : p.bodyTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        return hasKey ? String(localized: "已填本机密钥 · \(model)") : String(localized: "\(pricing.badge) · 未填密钥")
    case .tencentTmt:
        return hasKey ? String(localized: "已填 SecretId · \(p.endpoint.isEmpty ? "ap-guangzhou" : p.endpoint)") : String(localized: "\(pricing.badge) · 未填密钥")
    case .volcengineMt:
        return hasKey ? String(localized: "已填本机访问密钥") : String(localized: "\(pricing.badge) · 未填密钥")
    case .baiduFanyi:
        return hasKey ? String(localized: "已填本机 APP ID") : String(localized: "\(pricing.badge) · 未填密钥")
    case .deepLFree:
        return hasKey ? String(localized: "已保存本机 API 密钥") : String(localized: "\(pricing.badge) · 未填密钥")
    case .customHttp:
        return p.endpoint.isEmpty ? pricing.detail : p.endpoint
    }
}

private func translateKindShortTag(_ kind: TranslateProviderKind) -> String {
    translateProviderPricing(kind: kind).badge
}

private func translateKindTitle(_ kind: TranslateProviderKind) -> String {
    switch kind {
    case .microsoftEdge: String(localized: "微软翻译")
    case .googleFree: String(localized: "Google 翻译")
    case .bilibiliTranslate: String(localized: "bilibili 翻译")
    case .myMemory: "MyMemory"
    case .lingva: "Lingva"
    case .zhipuFree: String(localized: "智谱 GLM-4-Flash")
    case .siliconFlowFree: String(localized: "硅基流动免费模型")
    case .xiaomiMimo: String(localized: "小米 MiMo")
    case .tencentTmt: String(localized: "腾讯云翻译")
    case .volcengineMt: String(localized: "火山翻译")
    case .baiduFanyi: String(localized: "百度翻译")
    case .deepLFree: "DeepL"
    case .customHttp: String(localized: "自定义添加")
    }
}

private func translateKindHint(_ kind: TranslateProviderKind) -> String {
    switch kind {
    case .microsoftEdge: String(localized: "开箱免配置免费使用（必应 Web v3 接口，支持批量翻译）；仅网络受限时填写自建镜像地址。")
    case .googleFree: String(localized: "默认直连 Google 翻译，也可填入自建反向代理镜像地址。")
    case .bilibiliTranslate: String(localized: "B站开源 Index-Translate 免费公网接口，免密钥开箱即用；默认 Index-Translate-35B-A3B，也可改填 Index-Translate-9B / Index-Translate-2B。")
    case .myMemory: String(localized: "免密钥每日 5,000 字免费；选填邮箱可将免费额度提升至每日 50,000 字。")
    case .lingva: String(localized: "开源 Google 翻译前端代理；公共节点偶发限流，建议替换为你自己的实例地址。")
    case .zhipuFree: String(localized: "智谱开放平台官方永久免费模型（默认 glm-4-flash）；API 密钥仅保存在当前设备，不同步、不上传。")
    case .siliconFlowFree: String(localized: "硅基流动官方永久免费模型（默认 Qwen/Qwen2.5-7B-Instruct，也可填 Qwen/Qwen3-8B 等）；密钥仅存本机。")
    case .xiaomiMimo: String(localized: "小米 MiMo 开放平台限时免费模型（默认 mimo-v2-flash）；密钥仅存本机，限时活动以官方公告为准。")
    case .tencentTmt: String(localized: "每月 500 万字符免费额度；SecretId 与 SecretKey 仅保存在当前设备，不同步、不上传。")
    case .volcengineMt: String(localized: "每月 200 万字符免费额度，支持批量；AccessKeyId 与 SecretAccessKey 仅存本机。")
    case .baiduFanyi: String(localized: "百度翻译开放平台每月免费字符额度；APP ID 与密钥仅保存在当前设备。")
    case .deepLFree: String(localized: "每月 50 万字符免费，自动识别免费版（以 :fx 结尾）与专业版密钥；密钥仅存本机。")
    case .customHttp: String(localized: "支持模板变量 {{text}}、{{from}}、{{to_upper}}、{{key}}，兼容 DeepLX 与 LibreTranslate。")
    }
}

private func translateKindNeedsKey(_ kind: TranslateProviderKind) -> Bool {
    translateProviderPricing(kind: kind).needsKey
}

private func translateKindNeedsSecret(_ kind: TranslateProviderKind) -> Bool {
    translateProviderPricing(kind: kind).needsSecret
}

private func translateDefaultName(_ kind: TranslateProviderKind) -> String {
    switch kind {
    case .customHttp: ""
    default: translateKindTitle(kind)
    }
}

private func translateDefaultEndpoint(_ kind: TranslateProviderKind) -> String {
    switch kind {
    case .tencentTmt: "ap-guangzhou"
    case .lingva: "https://lingva.ml"
    default: ""
    }
}

struct TranslateSettingsSection: View {
    let core: YuyueCore

    @AppStorage(TranslatePrefs.aiModeKey) private var aiModeRaw = TranslatePrefs.AiMode.onDemand.rawValue

    @State private var providers: [TranslateProviderConfig] = []
    @State private var langPrefs: TranslateLanguagePrefs = TranslateLanguagePrefs(primaryTarget: "zh-Hans", secondaryTarget: "en")
    @State private var supportedLangs: [TranslateLanguageOption] = translateSupportedLanguages()
    #if !os(macOS)
    @State private var editing: TranslateProviderConfig?
    @State private var pingStates: [String: TranslatePingState] = [:]
    #endif
    @State private var addingNew = false
    @State private var dropTargetID: String?
    @State private var errorMsg: String?

    private var aiModeBinding: Binding<TranslatePrefs.AiMode> {
        Binding(
            get: { TranslatePrefs.AiMode(rawValue: aiModeRaw) ?? .onDemand },
            set: {
                aiModeRaw = $0.rawValue
                #if os(macOS)
                ToolsFocus.shared.flash(String(localized: "书伴 AI 精翻"), $0.title)
                #endif
                NotificationCenter.default.post(name: .translateSettingsChanged, object: nil)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            #if os(macOS)
            let focus = ToolsFocus.shared
            let _ = focus.tick
            SettingsCard {
                ForEach(Array(providers.enumerated()), id: \.element.id) { idx, provider in
                    TranslateProviderRowMac(
                        provider: provider,
                        baseSubtitle: translateProviderSubtitle(provider),
                        pingState: focus.pingStates[provider.id] ?? .idle,
                        selected: focus.selected == .translate(provider.id),
                        canMoveUp: idx > 0,
                        canMoveDown: idx < providers.count - 1,
                        showReorder: providers.count > 1,
                        isDropTarget: dropTargetID == provider.id,
                        onMoveUp: { move(at: idx, by: -1) },
                        onMoveDown: { move(at: idx, by: 1) },
                        onTest: { focus.ping(provider) },
                        onSelect: { focus.selected = .translate(provider.id) },
                        onToggle: { on in toggle(provider, enabled: on) },
                        onRemove: { remove(provider) }
                    )
                    .draggable(provider.id) {
                        HStack(spacing: 7) {
                            TranslateBrandOrb(source: .provider(provider.kind), size: 18)
                            Text(provider.name)
                                .font(.yy(size: 12, weight: .medium))
                                .foregroundStyle(YYColor.t1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(YYColor.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.75))
                    }
                    .dropDestination(for: String.self) { ids, _ in
                        dropTargetID = nil
                        guard let draggedID = ids.first else { return false }
                        return reorder(draggedID: draggedID, ontoID: provider.id)
                    } isTargeted: { targeted in
                        dropTargetID = targeted ? provider.id : (dropTargetID == provider.id ? nil : dropTargetID)
                    }
                }
                ForeignAddServiceRow(
                    title: String(localized: "添加翻译引擎"),
                    detail: String(localized: "bilibili 翻译、智谱 GLM、硅基流动、小米 MiMo、腾讯云、火山、百度、DeepL…")
                ) {
                    addingNew = true
                }
            }
            SettingsCard {
                SettingsRow(String(localized: "首选目标语言"), detail: String(localized: "翻译外文时的默认目标语言（自动互译）")) {
                    languageMenu(current: langPrefs.primaryTarget) { next in
                        updateLanguagePrefs(primary: next, secondary: langPrefs.secondaryTarget)
                    }
                }
                SettingsRow(String(localized: "第二目标语言"), detail: String(localized: "选中文字已是首选语言时，自动互译为此语言")) {
                    languageMenu(current: langPrefs.secondaryTarget) { next in
                        updateLanguagePrefs(primary: langPrefs.primaryTarget, secondary: next)
                    }
                }
                SettingsRow(String(localized: "书伴 AI 精翻"), detail: String(localized: "查词 / 划句翻译卡片中如何调用书伴大模型"), stackWhenNarrow: true) {
                    YYSegments(
                        items: TranslatePrefs.AiMode.allCases.map { ($0, $0.title) },
                        selection: aiModeBinding,
                        small: true
                    )
                    .frame(width: 210)
                }
            }
            #else
            YYGroup {
                ForEach(Array(providers.enumerated()), id: \.element.id) { idx, provider in
                    providerRowPhone(provider, index: idx)
                        .draggable(provider.id)
                        .dropDestination(for: String.self) { ids, _ in
                            dropTargetID = nil
                            guard let draggedID = ids.first else { return false }
                            return reorder(draggedID: draggedID, ontoID: provider.id)
                        } isTargeted: { targeted in
                            dropTargetID = targeted ? provider.id : (dropTargetID == provider.id ? nil : dropTargetID)
                        }
                }
                Button { addingNew = true } label: {
                    HStack(spacing: YYUI.s(10)) {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: YYUI.s(24), height: YYUI.s(24))
                            .background(YYColor.inset, in: .circle)
                        Text("添加翻译引擎")
                            .font(YYUI.font(11.5))
                            .foregroundStyle(YYColor.t2)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(YYUI.font(9.5, .semibold))
                            .foregroundStyle(YYColor.t3)
                    }
                    .padding(.vertical, YYUI.s(8))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            if providers.count > 1 {
                HStack {
                    Spacer()
                    Button("全部检查") {
                        for p in providers { pingPhone(p) }
                    }
                    .font(YYUI.font(10.5, .medium))
                    .foregroundStyle(YYColor.t2)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 4)
            }
            YYGroup {
                YYRow(title: String(localized: "首选目标语言")) {
                    languageMenu(current: langPrefs.primaryTarget) { next in
                        updateLanguagePrefs(primary: next, secondary: langPrefs.secondaryTarget)
                    }
                }
                YYRow(title: String(localized: "第二目标语言")) {
                    languageMenu(current: langPrefs.secondaryTarget) { next in
                        updateLanguagePrefs(primary: langPrefs.primaryTarget, secondary: next)
                    }
                }
                VStack(alignment: .leading, spacing: YYUI.s(6)) {
                    Text("书伴 AI 精翻").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                    YYSegments(
                        items: TranslatePrefs.AiMode.allCases.map { ($0, $0.title) },
                        selection: aiModeBinding,
                        small: true
                    )
                }
                .padding(.vertical, YYUI.s(8))
            }
            #endif
            if let errorMsg {
                Label(errorMsg, systemImage: "exclamationmark.circle")
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.danger)
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .translateSettingsChanged)) { _ in reload() }
        .sheet(isPresented: $addingNew) {
            TranslateProviderAddSheet(core: core) { saved, latencyMs in
                addingNew = false
                reload()
                #if os(macOS)
                if let latencyMs {
                    ToolsFocus.shared.pingStates[saved.id] = .ok(latencyMs)
                }
                ToolsFocus.shared.selected = .translate(saved.id)
                ToolsFocus.shared.tick &+= 1
                ToolsFocus.shared.flash(saved.name, String(localized: "已添加"))
                #else
                if let latencyMs {
                    pingStates[saved.id] = .ok(latencyMs)
                }
                #endif
                NotificationCenter.default.post(name: .translateSettingsChanged, object: nil)
            } onClose: {
                addingNew = false
            }
            .buttonStyle(.automatic)
            .paperWindow()
            #if os(iOS)
            .presentationDragIndicator(.visible)
            #endif
        }
        #if !os(macOS)
        .sheet(item: $editing) { prov in
            TranslateProviderEditSheet(core: core, existing: prov) {
                editing = nil
                reload()
                NotificationCenter.default.post(name: .translateSettingsChanged, object: nil)
            } onClose: {
                editing = nil
            }
            .paperWindow()
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        #endif
    }

    #if !os(macOS)
    private func providerRowPhone(_ p: TranslateProviderConfig, index: Int) -> some View {
        let ping = pingStates[p.id] ?? .idle
        let detail: String = switch ping {
        case .busy: String(localized: "正在检查连接…")
        case .failed(let msg): msg
        case .idle, .ok: translateProviderSubtitle(p)
        }
        let isError: Bool = if case .failed = ping { true } else { false }
        return HStack(spacing: YYUI.s(8)) {
            Button { editing = p } label: {
                HStack(spacing: YYUI.s(8)) {
                    TranslateBrandOrb(source: .provider(p.kind), size: YYUI.s(24))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(p.name)
                                .font(YYUI.font(11.5, .medium))
                                .foregroundStyle(YYColor.t1)
                                .lineLimit(1)
                            TranslatePricingBadge(info: translateProviderPricing(kind: p.kind), compact: true)
                        }
                        Text(detail)
                            .font(YYUI.font(10))
                            .foregroundStyle(isError ? YYColor.danger : YYColor.t3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if case .busy = ping {
                        ProgressView().controlSize(.mini)
                    } else if case .ok(let ms) = ping {
                        SettingsPill("\(ms) ms", tone: .ok)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if providers.count > 1 {
                HStack(spacing: 1) {
                    YYRowIconButton(
                        systemName: "chevron.up",
                        helpText: String(localized: "上移"),
                        size: 24,
                        iconSize: 10,
                        disabled: index == 0
                    ) { move(at: index, by: -1) }
                    YYRowIconButton(
                        systemName: "chevron.down",
                        helpText: String(localized: "下移"),
                        size: 24,
                        iconSize: 10,
                        disabled: index == providers.count - 1
                    ) { move(at: index, by: 1) }
                }
            }
            YYSwitch(isOn: Binding(
                get: { p.enabled },
                set: { on in toggle(p, enabled: on) }
            ), label: p.name)
        }
        .padding(.vertical, YYUI.s(6))
        .overlay(alignment: .top) {
            if dropTargetID == p.id {
                Capsule().fill(YYColor.t2).frame(height: 1.5)
            }
        }
        .contextMenu {
            if providers.count > 1 {
                Button("上移") { move(at: index, by: -1) }.disabled(index == 0)
                Button("下移") { move(at: index, by: 1) }.disabled(index == providers.count - 1)
                Divider()
            }
            Button("配置") { editing = p }
            Button("检查连接") { pingPhone(p) }
            Button("移除", role: .destructive) { remove(p) }
        }
    }

    private func pingPhone(_ p: TranslateProviderConfig) {
        let id = p.id
        pingStates[id] = .busy
        let creds = TranslatePrefs.credentials(for: id)
        Task {
            let res = await TranslateHttpClient.shared.execute(
                provider: p,
                credentials: creds,
                texts: ["Hello world"],
                sourceLang: "en",
                targetLang: "zh-Hans"
            )
            if res.ok, !res.translations.isEmpty {
                pingStates[id] = .ok(res.latencyMs)
            } else {
                pingStates[id] = .failed(res.errorMessage ?? String(localized: "连接失败"))
            }
        }
    }
    #endif

    private func languageMenu(current: String, onSelect: @escaping (String) -> Void) -> some View {
        Menu {
            Picker(String(localized: "语言"), selection: Binding<String>(
                get: { current },
                set: { onSelect($0) }
            )) {
                ForEach(supportedLangs, id: \.code) { lang in
                    Text(lang.nativeName).tag(lang.code)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Text(TranslateLanguageHelper.label(for: current, in: supportedLangs))
                    .font(.yy(size: 12))
                    .foregroundStyle(YYColor.t2)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(YYColor.inset, in: .capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func updateLanguagePrefs(primary: String, secondary: String) {
        let next = TranslateLanguagePrefs(primaryTarget: primary, secondaryTarget: secondary)
        if let saved = try? core.setTranslateLanguagePrefs(prefs: next) {
            langPrefs = saved
            #if os(macOS)
            ToolsFocus.shared.flash(
                String(localized: "翻译目标语言"),
                "\(TranslateLanguageHelper.label(for: saved.primaryTarget, in: supportedLangs)) ⇄ \(TranslateLanguageHelper.label(for: saved.secondaryTarget, in: supportedLangs))"
            )
            #endif
            NotificationCenter.default.post(name: .translateSettingsChanged, object: nil)
        }
    }

    private func reload() {
        providers = (try? core.translateProviders()) ?? []
        supportedLangs = translateSupportedLanguages()
        langPrefs = TranslateLanguageHelper.loadPrefs(core: core)
    }

    private func toggle(_ p: TranslateProviderConfig, enabled: Bool) {
        var next = p
        next.enabled = enabled
        do {
            _ = try core.saveTranslateProvider(provider: next)
            errorMsg = nil
            reload()
            #if os(macOS)
            ToolsFocus.shared.tick &+= 1
            ToolsFocus.shared.flash(p.name, enabled ? String(localized: "已开启") : String(localized: "已停用"))
            #endif
            NotificationCenter.default.post(name: .translateSettingsChanged, object: nil)
        } catch {
            errorMsg = Library.message(for: error)
        }
    }

    private func move(at index: Int, by delta: Int) {
        let target = index + delta
        guard providers.indices.contains(index), providers.indices.contains(target) else { return }
        let movedName = providers[index].name
        var ids = providers.map(\.id)
        ids.swapAt(index, target)
        withAnimation(YYMotion.quick) {
            try? core.orderTranslateProviders(ids: ids)
            reload()
        }
        #if os(macOS)
        ToolsFocus.shared.tick &+= 1
        ToolsFocus.shared.flash(movedName, String(localized: "顺序已更新"))
        #endif
        NotificationCenter.default.post(name: .translateSettingsChanged, object: nil)
    }

    private func reorder(draggedID: String, ontoID: String) -> Bool {
        guard draggedID != ontoID,
              let from = providers.firstIndex(where: { $0.id == draggedID }),
              let to = providers.firstIndex(where: { $0.id == ontoID })
        else { return false }
        let movedName = providers[from].name
        var ids = providers.map(\.id)
        let moved = ids.remove(at: from)
        ids.insert(moved, at: to)
        withAnimation(YYMotion.quick) {
            try? core.orderTranslateProviders(ids: ids)
            reload()
        }
        #if os(macOS)
        ToolsFocus.shared.tick &+= 1
        ToolsFocus.shared.flash(movedName, String(localized: "顺序已更新"))
        #endif
        NotificationCenter.default.post(name: .translateSettingsChanged, object: nil)
        return true
    }

    private func remove(_ p: TranslateProviderConfig) {
        withAnimation(YYMotion.quick) {
            try? core.removeTranslateProvider(id: p.id)
            TranslatePrefs.deleteCredentials(for: p.id)
            reload()
        }
        #if os(macOS)
        if ToolsFocus.shared.selected == .translate(p.id) {
            ToolsFocus.shared.selected = nil
        }
        ToolsFocus.shared.pingStates.removeValue(forKey: p.id)
        ToolsFocus.shared.tick &+= 1
        ToolsFocus.shared.flash(p.name, String(localized: "已移除"))
        #endif
        NotificationCenter.default.post(name: .translateSettingsChanged, object: nil)
    }
}

#if os(macOS)
private struct TranslateProviderRowMac: View {
    let provider: TranslateProviderConfig
    let baseSubtitle: String
    let pingState: TranslatePingState
    let selected: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let showReorder: Bool
    let isDropTarget: Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onTest: () -> Void
    let onSelect: () -> Void
    let onToggle: (Bool) -> Void
    let onRemove: () -> Void

    @State private var hovered = false

    private var showControls: Bool { hovered || selected }

    private var detailText: String {
        switch pingState {
        case .busy: String(localized: "正在检查连接…")
        case .failed(let msg): msg
        case .idle, .ok: baseSubtitle
        }
    }

    private var isFailed: Bool {
        if case .failed = pingState { return true }
        return false
    }

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Button(action: onSelect) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(YYColor.t3)
                        .opacity(showControls ? 0.55 : 0)
                        .frame(width: 12)
                        .help(String(localized: "拖拽调整顺序"))

                    TranslateBrandOrb(source: .provider(provider.kind), size: 26)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(provider.name)
                                .font(.yy(size: 12.5, weight: .medium))
                                .foregroundStyle(YYColor.t1)
                                .lineLimit(1)
                            TranslatePricingBadge(info: translateProviderPricing(kind: provider.kind), compact: false)
                        }
                        Text(detailText)
                            .font(.yy(size: 10.5))
                            .foregroundStyle(isFailed ? YYColor.danger : YYColor.t3)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 8)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focusable(false)

            if showReorder {
                HStack(spacing: 1) {
                    YYRowIconButton(
                        systemName: "chevron.up",
                        helpText: String(localized: "上移顺序"),
                        disabled: !canMoveUp,
                        action: onMoveUp
                    )
                    YYRowIconButton(
                        systemName: "chevron.down",
                        helpText: String(localized: "下移顺序"),
                        disabled: !canMoveDown,
                        action: onMoveDown
                    )
                }
                .opacity(showControls ? 1 : 0)
                .allowsHitTesting(showControls)
            }

            if case .busy = pingState {
                ProgressView()
                    .controlSize(.mini)
            } else if case .ok(let ms) = pingState {
                SettingsPill("\(ms) ms", tone: .ok)
                    .monospacedDigit()
            }

            SettingsSwitch(isOn: Binding(
                get: { provider.enabled },
                set: onToggle
            ))
            .padding(.leading, 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 48)
        .background(
            selected ? YYColor.t1.opacity(0.06) : hovered ? YYColor.t1.opacity(0.04) : .clear,
            in: .rect(cornerRadius: 9)
        )
        .padding(4)
        .overlay(alignment: .top) {
            if isDropTarget {
                Capsule()
                    .fill(YYColor.t2)
                    .frame(height: 1.5)
                    .padding(.horizontal, 14)
            }
        }
        .onHover { hovered = $0 }
        .contextMenu {
            if showReorder {
                Button("上移", action: onMoveUp).disabled(!canMoveUp)
                Button("下移", action: onMoveDown).disabled(!canMoveDown)
                Divider()
            }
            Button("在右侧配置", action: onSelect)
            Button("检查连接", action: onTest)
            Button("移除", role: .destructive, action: onRemove)
        }
    }
}

/// Live-editing right-inspector panel matching `ServicePanel` in 设置 · 书伴.
struct TranslateProviderInspectorPanel: View {
    let core: YuyueCore
    let providerID: String
    let onBack: () -> Void

    @State private var kind: TranslateProviderKind
    @State private var name: String
    @State private var endpoint: String
    @State private var httpMethod: String
    @State private var headersJson: String
    @State private var bodyTemplate: String
    @State private var resultJsonPath: String
    @State private var apiKey: String
    @State private var apiSecret: String
    @State private var enabled: Bool
    @State private var exists: Bool
    @State private var saveError: String?

    init(core: YuyueCore, providerID: String, onBack: @escaping () -> Void) {
        self.core = core
        self.providerID = providerID
        self.onBack = onBack
        let found = (try? core.translateProviders())?.first(where: { $0.id == providerID })
        _kind = State(initialValue: found?.kind ?? .microsoftEdge)
        _name = State(initialValue: found?.name ?? "")
        _endpoint = State(initialValue: found?.endpoint ?? "")
        _httpMethod = State(initialValue: (found?.httpMethod.isEmpty == false ? found!.httpMethod : "POST"))
        _headersJson = State(initialValue: found?.headersJson ?? "")
        _bodyTemplate = State(initialValue: found?.bodyTemplate ?? "")
        _resultJsonPath = State(initialValue: found?.resultJsonPath ?? "")
        _apiKey = State(initialValue: found.map { TranslatePrefs.apiKey(for: $0.id) } ?? "")
        _apiSecret = State(initialValue: found.map { TranslatePrefs.apiSecret(for: $0.id) } ?? "")
        _enabled = State(initialValue: found?.enabled ?? true)
        _exists = State(initialValue: found != nil)
    }

    private var currentConfig: TranslateProviderConfig {
        TranslateProviderConfig(
            id: providerID,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            kind: kind,
            enabled: enabled,
            endpoint: endpoint,
            httpMethod: kind == .customHttp ? httpMethod : "",
            headersJson: kind == .customHttp ? headersJson : "",
            bodyTemplate: (kind == .customHttp || translateKindHasModel(kind)) ? bodyTemplate : "",
            resultJsonPath: kind == .customHttp ? resultJsonPath : ""
        )
    }

    var body: some View {
        let focus = ToolsFocus.shared
        let ping = focus.pingStates[providerID] ?? .idle
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? String(localized: "未命名")
            : name.trimmingCharacters(in: .whitespacesAndNewlines)
        if exists {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    ForeignInspectorBackButton(
                        title: String(localized: "概览"),
                        action: onBack
                    )
                    PanelHeader(
                        title: displayName,
                        detail: "\(enabled ? String(localized: "已开启") : String(localized: "已停用")) · \(translateKindShortTag(kind))"
                    ) {
                        TranslateBrandOrb(source: .provider(kind), size: 28)
                    }
                    TranslateProviderFormCard(
                        kind: kind,
                        name: $name,
                        endpoint: $endpoint,
                        httpMethod: $httpMethod,
                        headersJson: $headersJson,
                        bodyTemplate: $bodyTemplate,
                        resultJsonPath: $resultJsonPath,
                        apiKey: $apiKey,
                        apiSecret: $apiSecret,
                        onSubmit: { persist(resetPing: false, announce: true) }
                    ) {
                        EmptyView()
                    }
                    if let saveError {
                        Text(saveError)
                            .font(.yy(size: 11))
                            .lineSpacing(2)
                            .foregroundStyle(YYColor.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 6)
                    }
                    PanelCard {
                        PanelButton(systemImage: "waveform.path.ecg", tint: YYColor.ok) {
                            Text("检查连接").foregroundStyle(YYColor.ok)
                            Spacer(minLength: 8)
                            switch ping {
                            case .busy:
                                ProgressView().controlSize(.mini)
                            case .ok(let ms):
                                SettingsPill(String(localized: "正常 · \(ms) ms"), tone: .ok)
                                    .monospacedDigit()
                            case .failed(let msg):
                                Text(msg)
                                    .font(.yy(size: PanelScale.k * 10.5))
                                    .foregroundStyle(YYColor.danger)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.trailing)
                            case .idle:
                                EmptyView()
                            }
                        } action: {
                            persist(resetPing: false, announce: false)
                            focus.ping(currentConfig)
                        }
                    }
                    PanelDestructive(String(localized: "移除 \(displayName)")) {
                        try? core.removeTranslateProvider(id: providerID)
                        TranslatePrefs.deleteCredentials(for: providerID)
                        exists = false
                        focus.pingStates.removeValue(forKey: providerID)
                        focus.tick &+= 1
                        focus.flash(displayName, String(localized: "已移除"))
                        NotificationCenter.default.post(name: .translateSettingsChanged, object: nil)
                        onBack()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)

                Rectangle().fill(YYColor.line).frame(height: 0.5)
            }
            .onChange(of: name) { persist(resetPing: false, announce: false) }
            .onChange(of: endpoint) { persist(resetPing: true, announce: false) }
            .onChange(of: httpMethod) { persist(resetPing: true, announce: true) }
            .onChange(of: headersJson) { persist(resetPing: true, announce: false) }
            .onChange(of: bodyTemplate) { persist(resetPing: true, announce: false) }
            .onChange(of: resultJsonPath) { persist(resetPing: true, announce: false) }
            .onChange(of: apiKey) { persist(resetPing: true, announce: false) }
            .onChange(of: apiSecret) { persist(resetPing: true, announce: false) }
            .onChange(of: focus.tick) {
                if let current = (try? core.translateProviders())?.first(where: { $0.id == providerID }) {
                    enabled = current.enabled
                } else {
                    exists = false
                    onBack()
                }
            }
        } else {
            Color.clear.onAppear(perform: onBack)
        }
    }

    private func persist(resetPing: Bool, announce: Bool) {
        let cfg = currentConfig
        guard !cfg.name.isEmpty else {
            saveError = String(localized: "请填写翻译引擎名称")
            return
        }
        do {
            _ = try core.saveTranslateProvider(provider: cfg)
            saveError = nil
        } catch {
            saveError = Library.message(for: error)
            return
        }
        TranslatePrefs.setApiKey(apiKey, for: providerID)
        TranslatePrefs.setApiSecret(apiSecret, for: providerID)
        if resetPing {
            ToolsFocus.shared.pingStates[providerID] = .idle
        }
        ToolsFocus.shared.tick &+= 1
        if announce {
            ToolsFocus.shared.flash(cfg.name)
        }
        NotificationCenter.default.post(name: .translateSettingsChanged, object: nil)
    }
}
#endif

private enum CustomTranslateHttpFormat: String, CaseIterable {
    case deeplx
    case libreTranslate
    case advanced

    var title: String {
        switch self {
        case .deeplx: "DeepLX"
        case .libreTranslate: "LibreTranslate"
        case .advanced: String(localized: "自定义 JSON")
        }
    }

    var namePlaceholder: String {
        switch self {
        case .deeplx: String(localized: "如「我的 DeepLX」")
        case .libreTranslate: String(localized: "如「我的 LibreTranslate」")
        case .advanced: String(localized: "如「自建翻译接口」")
        }
    }

    var endpointPlaceholder: String {
        switch self {
        case .deeplx: "http://127.0.0.1:1188/translate"
        case .libreTranslate: "https://libretranslate.com/translate"
        case .advanced: "https://example.com/translate"
        }
    }

    static let deeplxHeaders = "{\"Authorization\":\"Bearer {{key}}\"}"
    static let deeplxBody = "{\"text\":\"{{text}}\",\"source_lang\":\"{{from_upper}}\",\"target_lang\":\"{{to_upper}}\"}"
    static let deeplxPath = "$.data"

    static let libreBody = "{\"q\":\"{{text}}\",\"source\":\"{{from_short}}\",\"target\":\"{{to_short}}\",\"api_key\":\"{{key}}\"}"
    static let librePath = "$.translatedText"

    static func detect(httpMethod: String, headersJson: String, bodyTemplate: String, resultJsonPath: String) -> Self {
        let method = httpMethod.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let headers = headersJson.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = bodyTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = resultJsonPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if method != "GET" && path == deeplxPath && (body.isEmpty || body == deeplxBody)
            && (headers.isEmpty || headers == deeplxHeaders) {
            return .deeplx
        }
        if method != "GET" && path == librePath && body == libreBody && headers.isEmpty {
            return .libreTranslate
        }
        return .advanced
    }
}

/// Shared `PanelCard` key-value form for translation providers (inspector, add form step, and iOS edit sheet).
private struct TranslateProviderFormCard<Footer: View>: View {
    let kind: TranslateProviderKind
    @Binding var name: String
    @Binding var endpoint: String
    @Binding var httpMethod: String
    @Binding var headersJson: String
    @Binding var bodyTemplate: String
    @Binding var resultJsonPath: String
    @Binding var apiKey: String
    @Binding var apiSecret: String
    var onSubmit: () -> Void = {}
    @ViewBuilder var footer: () -> Footer
    @Environment(\.openURL) private var openURL
    @State private var customFormat: CustomTranslateHttpFormat

    init(
        kind: TranslateProviderKind,
        name: Binding<String>,
        endpoint: Binding<String>,
        httpMethod: Binding<String>,
        headersJson: Binding<String>,
        bodyTemplate: Binding<String>,
        resultJsonPath: Binding<String>,
        apiKey: Binding<String>,
        apiSecret: Binding<String>,
        onSubmit: @escaping () -> Void = {},
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.kind = kind
        _name = name
        _endpoint = endpoint
        _httpMethod = httpMethod
        _headersJson = headersJson
        _bodyTemplate = bodyTemplate
        _resultJsonPath = resultJsonPath
        _apiKey = apiKey
        _apiSecret = apiSecret
        self.onSubmit = onSubmit
        self.footer = footer
        _customFormat = State(initialValue: CustomTranslateHttpFormat.detect(
            httpMethod: httpMethod.wrappedValue,
            headersJson: headersJson.wrappedValue,
            bodyTemplate: bodyTemplate.wrappedValue,
            resultJsonPath: resultJsonPath.wrappedValue
        ))
    }

    private func applyFormat(_ next: CustomTranslateHttpFormat) {
        customFormat = next
        switch next {
        case .deeplx:
            httpMethod = "POST"
            headersJson = CustomTranslateHttpFormat.deeplxHeaders
            bodyTemplate = CustomTranslateHttpFormat.deeplxBody
            resultJsonPath = CustomTranslateHttpFormat.deeplxPath
        case .libreTranslate:
            httpMethod = "POST"
            headersJson = ""
            bodyTemplate = CustomTranslateHttpFormat.libreBody
            resultJsonPath = CustomTranslateHttpFormat.librePath
        case .advanced:
            if httpMethod.isEmpty { httpMethod = "POST" }
        }
    }

    var body: some View {
        let pricing = translateProviderPricing(kind: kind)
        VStack(alignment: .leading, spacing: 6) {
            PanelCard {
                if kind == .customHttp {
                    PanelRow {
                        Text("接口格式")
                    } trailing: {
                        YYSegments(
                            items: CustomTranslateHttpFormat.allCases.map { ($0, $0.title) },
                            selection: Binding(get: { customFormat }, set: { applyFormat($0) }),
                            small: true
                        )
                        .fixedSize()
                    }
                } else {
                    PanelRow {
                        Text("资费类型")
                    } trailing: {
                        HStack(spacing: 8) {
                            TranslatePricingBadge(info: pricing, compact: false)
                            if let url = URL(string: pricing.keyUrl), !pricing.keyUrl.isEmpty {
                                Button { openURL(url) } label: {
                                    YYOpenLabel(String(localized: "免费获取密钥"))
                                        .font(.yy(size: 11.5, weight: .medium))
                                        .foregroundStyle(YYTint.standard.accent)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                PanelField(
                    label: String(localized: "名称"),
                    text: $name,
                    prompt: kind == .customHttp ? customFormat.namePlaceholder : String(localized: "显示名称"),
                    mono: false,
                    submit: onSubmit
                )
                if kind == .bilibiliTranslate {
                    PanelField(label: String(localized: "模型"), text: $bodyTemplate, prompt: pricing.defaultModel, submit: onSubmit)
                    PanelField(label: String(localized: "接口地址"), text: $endpoint, prompt: String(localized: "可不填，留空直连官方"), submit: onSubmit)
                } else if translateKindIsFreeLLM(kind) {
                    PanelField(label: String(localized: "API 密钥"), text: $apiKey, prompt: String(localized: "粘贴免费 API 密钥"), secure: true, revealable: true, submit: onSubmit)
                    PanelField(label: String(localized: "模型"), text: $bodyTemplate, prompt: pricing.defaultModel, submit: onSubmit)
                    PanelField(label: String(localized: "接口地址"), text: $endpoint, prompt: String(localized: "可不填，留空直连官方"), submit: onSubmit)
                } else if kind == .tencentTmt {
                    PanelField(label: "SecretId", text: $apiKey, prompt: "AKID…", submit: onSubmit)
                    PanelField(label: "SecretKey", text: $apiSecret, prompt: String(localized: "粘贴密钥"), secure: true, revealable: true, submit: onSubmit)
                    PanelField(label: String(localized: "地域"), text: $endpoint, prompt: "ap-guangzhou", submit: onSubmit)
                } else if kind == .volcengineMt {
                    PanelField(label: "AccessKeyId", text: $apiKey, prompt: "AKLT…", submit: onSubmit)
                    PanelField(label: "SecretAccessKey", text: $apiSecret, prompt: String(localized: "粘贴密钥"), secure: true, revealable: true, submit: onSubmit)
                    PanelField(label: String(localized: "接口地址"), text: $endpoint, prompt: String(localized: "可不填，留空直连官方"), submit: onSubmit)
                } else if kind == .baiduFanyi {
                    PanelField(label: "APP ID", text: $apiKey, prompt: String(localized: "数字 APP ID"), submit: onSubmit)
                    PanelField(label: String(localized: "密钥"), text: $apiSecret, prompt: String(localized: "粘贴密钥"), secure: true, revealable: true, submit: onSubmit)
                    PanelField(label: String(localized: "接口地址"), text: $endpoint, prompt: String(localized: "可不填，留空直连官方"), submit: onSubmit)
                } else if kind == .deepLFree {
                    PanelField(label: String(localized: "API 密钥"), text: $apiKey, prompt: "xxxx…:fx", secure: true, revealable: true, submit: onSubmit)
                    PanelField(label: String(localized: "代理地址"), text: $endpoint, prompt: String(localized: "可不填"), submit: onSubmit)
                } else if kind == .myMemory {
                    PanelField(label: String(localized: "邮箱"), text: $apiKey, prompt: String(localized: "选填，提额至 5 万字/日"), submit: onSubmit)
                    PanelField(label: String(localized: "镜像地址"), text: $endpoint, prompt: String(localized: "可不填，留空直连"), submit: onSubmit)
                } else if kind == .customHttp {
                    PanelField(
                        label: String(localized: "接口地址"),
                        text: $endpoint,
                        prompt: customFormat.endpointPlaceholder,
                        submit: onSubmit
                    )
                    PanelField(
                        label: String(localized: "访问密钥"),
                        text: $apiKey,
                        prompt: String(localized: "选填，未设鉴权可留空"),
                        secure: true,
                        revealable: true,
                        submit: onSubmit
                    )
                    if customFormat == .advanced {
                        PanelRow {
                            Text("方式")
                        } trailing: {
                            YYSegments(items: [("POST", "POST"), ("GET", "GET")], selection: $httpMethod, small: true)
                                .frame(width: 112)
                        }
                        PanelField(label: String(localized: "请求头"), text: $headersJson, prompt: String(localized: "选填 JSON"), submit: onSubmit)
                        if httpMethod == "POST" {
                            PanelStackedField(
                                label: String(localized: "请求体"),
                                text: $bodyTemplate,
                                placeholder: "{\"text\":\"{{text}}\",\"target_lang\":\"{{to_upper}}\"}",
                                caption: "{{text}} {{from}} {{to_upper}}",
                                multiline: true,
                                onSubmit: onSubmit
                            )
                        }
                        PanelField(label: String(localized: "译文路径"), text: $resultJsonPath, prompt: "$.data", submit: onSubmit)
                    }
                } else {
                    PanelField(
                        label: kind == .lingva ? String(localized: "实例地址") : String(localized: "镜像地址"),
                        text: $endpoint,
                        prompt: kind == .lingva ? "https://lingva.ml" : String(localized: "可不填，留空直连"),
                        submit: onSubmit
                    )
                }
                footer()
            }
            if kind == .customHttp && customFormat != .advanced {
                PanelHint(String(localized: "只需填写名称与接口地址即可测试连接；如服务端开启了鉴权再填访问密钥，无需手写 JSON 模板。"))
            } else {
                PanelHint(translateKindHint(kind))
            }
        }
    }
}

/// Companion-style grouped service grid + custom footer card modal for adding a translation provider.
private struct TranslateProviderAddSheet: View {
    private enum Step: Equatable {
        case pick
        case form(TranslateProviderKind)
    }

    private struct GroupDef: Identifiable {
        let id: String
        let title: String
        let kinds: [TranslateProviderKind]
    }

    #if os(macOS)
    private static let columns = 3
    #else
    private static let columns = 2
    #endif

    private static let groups: [GroupDef] = [
        GroupDef(id: "free", title: String(localized: "免密钥免费"), kinds: [.microsoftEdge, .googleFree, .bilibiliTranslate, .myMemory, .lingva]),
        GroupDef(id: "llm", title: String(localized: "免费 / 限时免费大模型"), kinds: [.zhipuFree, .siliconFlowFree, .xiaomiMimo]),
        GroupDef(id: "quota", title: String(localized: "官方免费额度"), kinds: [.tencentTmt, .volcengineMt, .baiduFanyi, .deepLFree]),
    ]

    let core: YuyueCore
    let onAdded: (TranslateProviderConfig, Int?) -> Void
    let onClose: () -> Void

    @State private var step: Step = .pick
    @State private var query = ""
    @State private var name = ""
    @State private var endpoint = ""
    @State private var httpMethod = "POST"
    @State private var headersJson = ""
    @State private var bodyTemplate = CustomTranslateHttpFormat.deeplxBody
    @State private var resultJsonPath = CustomTranslateHttpFormat.deeplxPath
    @State private var apiKey = ""
    @State private var apiSecret = ""
    @State private var checking = false
    @State private var checkGeneration = 0
    @State private var checkTask: Task<Void, Never>?
    @State private var errorMsg: String?

    var body: some View {
        Group {
            switch step {
            case .pick:
                pickerView.transition(YYMotion.swap)
            case .form(let kind):
                formView(kind).transition(YYMotion.swap)
            }
        }
        .animation(YYMotion.standard, value: step)
        .padding(.horizontal, YYUI.s(16))
        .padding(.bottom, YYUI.s(16))
        .padding(.top, YYUI.sheetGrabberTop)
        #if os(macOS)
        .frame(width: 480, height: step == .pick ? 540 : 468, alignment: .top)
        .background(MacPaperSize(width: 480, height: step == .pick ? 540 : 468))
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        #endif
        .background(YYColor.bg)
        .onDisappear { cancelCheck() }
    }

    private func filteredKinds(in group: GroupDef) -> [TranslateProviderKind] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return group.kinds }
        return group.kinds.filter { kind in
            let title = translateKindTitle(kind)
            let pricing = translateProviderPricing(kind: kind)
            return title.localizedCaseInsensitiveContains(q)
                || pricing.badge.localizedCaseInsensitiveContains(q)
                || pricing.detail.localizedCaseInsensitiveContains(q)
                || String(describing: kind).localizedCaseInsensitiveContains(q)
        }
    }

    private var pickerView: some View {
        let allMatches = Self.groups.flatMap { filteredKinds(in: $0) }
        return VStack(alignment: .leading, spacing: 0) {
            YYSheetHeader(title: String(localized: "添加翻译引擎"), subtitle: String(localized: "工具"), close: onClose)
            HStack(spacing: YYUI.s(6)) {
                Image(systemName: "magnifyingglass")
                    .font(YYUI.font(10.5, .medium))
                    .foregroundStyle(YYColor.t3)
                TextField("", text: $query, prompt: Text("搜索翻译引擎，比如 微软、DeepL、智谱、小米"))
                    .textFieldStyle(.plain)
                    .font(YYUI.font(11.5))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onSubmit { if let first = allMatches.first { openForm(first) } }
            }
            .padding(.horizontal, YYUI.s(10))
            #if os(macOS)
            .frame(height: YYUI.s(32))
            #else
            .frame(height: YYUI.s(34))
            #endif
            .background(YYColor.inset, in: .rect(cornerRadius: YYUI.s(10)))
            .padding(.top, YYUI.s(10))

            ScrollView {
                VStack(alignment: .leading, spacing: YYUI.s(12)) {
                    ForEach(Self.groups) { group in
                        let items = filteredKinds(in: group)
                        if !items.isEmpty {
                            VStack(alignment: .leading, spacing: YYUI.s(5)) {
                                Text(group.title)
                                    .font(YYUI.font(10, .semibold))
                                    .foregroundStyle(YYColor.t3)
                                    .padding(.leading, YYUI.s(4))
                                LazyVGrid(
                                    columns: Array(repeating: GridItem(.flexible(), spacing: YYUI.s(6)), count: Self.columns),
                                    spacing: YYUI.s(6)
                                ) {
                                    ForEach(items, id: \.self) { kind in
                                        let pricing = translateProviderPricing(kind: kind)
                                        let freeHighlight = !pricing.needsKey || translateKindIsFreeLLM(kind)
                                        Button { openForm(kind) } label: {
                                            HStack(spacing: YYUI.s(8)) {
                                                ZStack(alignment: .topTrailing) {
                                                    TranslateBrandOrb(source: .provider(kind), size: YYUI.s(18))
                                                    if freeHighlight {
                                                        Circle()
                                                            .fill(YYColor.ok)
                                                            .frame(width: 5, height: 5)
                                                            .offset(x: 1.5, y: -1.5)
                                                    }
                                                }
                                                Text(translateKindTitle(kind))
                                                    .font(YYUI.font(11.5))
                                                    .foregroundStyle(YYColor.t1)
                                                    .lineLimit(1)
                                                Spacer(minLength: 0)
                                            }
                                        }
                                        .buttonStyle(PickCard())
                                        .help(Text("\(translateKindTitle(kind)) · \(pricing.badge)"))
                                    }
                                }
                            }
                        }
                    }
                    if allMatches.isEmpty {
                        Text("未找到匹配的内置引擎，可在下方自定义添加翻译接口")
                            .font(YYUI.font(11))
                            .foregroundStyle(YYColor.t3)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, YYUI.s(36))
                    }
                }
                .padding(.vertical, YYUI.s(12))
            }
            .scrollBounceBehavior(.basedOnSize)

            Button { openForm(.customHttp) } label: {
                HStack(spacing: YYUI.s(10)) {
                    Image(systemName: "plus")
                        .font(YYUI.font(12, .medium))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: YYUI.s(22), height: YYUI.s(22))
                    VStack(alignment: .leading, spacing: YYUI.s(1)) {
                        Text("自定义翻译接口")
                            .font(YYUI.font(11.5, .medium))
                            .foregroundStyle(YYColor.t1)
                        Text("兼容 DeepLX、LibreTranslate 或任意 HTTP JSON 翻译接口")
                            .font(YYUI.font(10))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(YYUI.font(9.5, .semibold))
                        .foregroundStyle(YYColor.t3)
                }
            }
            .buttonStyle(PickFooterCard())
            .padding(.top, YYUI.s(4))
        }
    }

    private func isFilled(_ kind: TranslateProviderKind) -> Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }
        if translateKindNeedsKey(kind) && apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if translateKindNeedsSecret(kind) && apiSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if kind == .customHttp && endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        return true
    }

    private func formView(_ kind: TranslateProviderKind) -> some View {
        let filled = isFilled(kind)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: YYUI.s(6)) {
                Button {
                    cancelCheck()
                    errorMsg = nil
                    step = .pick
                } label: {
                    Image(systemName: "chevron.left")
                        .font(YYUI.font(11, .semibold))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: YYUI.s(20), height: YYUI.s(26))
                        .contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "返回"))
                if kind != .customHttp {
                    TranslateBrandOrb(source: .provider(kind), size: 19)
                }
                YYSheetHeader(title: kind == .customHttp ? String(localized: "自定义翻译接口") : translateKindTitle(kind), subtitle: String(localized: "工具"), close: onClose)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    TranslateProviderFormCard(
                        kind: kind,
                        name: $name,
                        endpoint: $endpoint,
                        httpMethod: $httpMethod,
                        headersJson: $headersJson,
                        bodyTemplate: $bodyTemplate,
                        resultJsonPath: $resultJsonPath,
                        apiKey: $apiKey,
                        apiSecret: $apiSecret,
                        onSubmit: { if filled && !checking { checkAndAdd(kind) } }
                    ) {
                        PanelButton(systemImage: "waveform.path.ecg", tint: YYColor.ok) {
                            Text("检查并添加").foregroundStyle(YYColor.ok)
                            Spacer(minLength: 8)
                            if checking {
                                ProgressView().controlSize(.mini)
                            } else if !filled {
                                let reason: String = {
                                    if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        return String(localized: "先填名称")
                                    }
                                    if kind == .customHttp && endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        return String(localized: "先填地址")
                                    }
                                    return translateKindNeedsKey(kind) ? String(localized: "先填密钥") : String(localized: "先填必填项")
                                }()
                                Text(reason)
                                    .font(.yy(size: PanelScale.k * 10.5))
                                    .foregroundStyle(YYColor.t3)
                            }
                        } action: {
                            guard filled && !checking else { return }
                            checkAndAdd(kind)
                        }
                        .opacity(filled || checking ? 1 : 0.55)
                    }

                    if let errorMsg {
                        Text(errorMsg)
                            .font(.yy(size: 11))
                            .lineSpacing(2)
                            .foregroundStyle(YYColor.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 6)
                    }

                    if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && (kind != .customHttp || !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        && !checking {
                        Button("跳过检查，直接添加") {
                            saveProvider(kind, latencyMs: nil)
                        }
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t2)
                        .buttonStyle(.plain)
                        .padding(.horizontal, 6)
                    }
                }
                .padding(.top, 2)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func openForm(_ kind: TranslateProviderKind) {
        cancelCheck()
        name = translateDefaultName(kind)
        endpoint = translateDefaultEndpoint(kind)
        httpMethod = "POST"
        headersJson = kind == .customHttp ? "{\"Authorization\":\"Bearer {{key}}\"}" : ""
        bodyTemplate = kind == .customHttp
            ? "{\"text\":\"{{text}}\",\"source_lang\":\"{{from_upper}}\",\"target_lang\":\"{{to_upper}}\"}"
            : ""
        resultJsonPath = "$.data"
        apiKey = ""
        apiSecret = ""
        errorMsg = nil
        step = .form(kind)
    }

    private func cancelCheck() {
        checkGeneration &+= 1
        checkTask?.cancel()
        checkTask = nil
        checking = false
    }

    private func draftConfig(_ kind: TranslateProviderKind) -> TranslateProviderConfig {
        TranslateProviderConfig(
            id: "",
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            kind: kind,
            enabled: true,
            endpoint: endpoint,
            httpMethod: kind == .customHttp ? httpMethod : "",
            headersJson: kind == .customHttp ? headersJson : "",
            bodyTemplate: (kind == .customHttp || translateKindHasModel(kind)) ? bodyTemplate : "",
            resultJsonPath: kind == .customHttp ? resultJsonPath : ""
        )
    }

    private func checkAndAdd(_ kind: TranslateProviderKind) {
        cancelCheck()
        let gen = checkGeneration
        let draft = draftConfig(kind)
        let creds = TranslateCredentials(apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines), apiSecret: apiSecret.trimmingCharacters(in: .whitespacesAndNewlines), bearerToken: "")
        checking = true
        errorMsg = nil
        checkTask = Task {
            let res = await TranslateHttpClient.shared.execute(
                provider: draft,
                credentials: creds,
                texts: ["Hello world"],
                sourceLang: "en",
                targetLang: "zh-Hans"
            )
            guard !Task.isCancelled, gen == checkGeneration, step == .form(kind) else { return }
            checkTask = nil
            checking = false
            if res.ok, !res.translations.isEmpty {
                saveProvider(kind, latencyMs: res.latencyMs)
            } else {
                errorMsg = res.errorMessage ?? String(localized: "连接失败")
            }
        }
    }

    private func saveProvider(_ kind: TranslateProviderKind, latencyMs: Int?) {
        cancelCheck()
        do {
            let saved = try core.saveTranslateProvider(provider: draftConfig(kind))
            TranslatePrefs.setApiKey(apiKey, for: saved.id)
            TranslatePrefs.setApiSecret(apiSecret, for: saved.id)
            onAdded(saved, latencyMs)
        } catch {
            errorMsg = Library.message(for: error)
        }
    }
}

#if !os(macOS)
private struct TranslateProviderEditSheet: View {
    let core: YuyueCore
    let existing: TranslateProviderConfig
    let onSaved: () -> Void
    let onClose: () -> Void

    @State private var name: String
    @State private var endpoint: String
    @State private var httpMethod: String
    @State private var headersJson: String
    @State private var bodyTemplate: String
    @State private var resultJsonPath: String
    @State private var apiKey: String
    @State private var apiSecret: String
    @State private var ping: TranslatePingState = .idle
    @State private var errorMsg: String?

    init(
        core: YuyueCore,
        existing: TranslateProviderConfig,
        onSaved: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.core = core
        self.existing = existing
        self.onSaved = onSaved
        self.onClose = onClose
        _name = State(initialValue: existing.name)
        _endpoint = State(initialValue: existing.endpoint)
        _httpMethod = State(initialValue: existing.httpMethod.isEmpty ? "POST" : existing.httpMethod)
        _headersJson = State(initialValue: existing.headersJson)
        _bodyTemplate = State(initialValue: existing.bodyTemplate)
        _resultJsonPath = State(initialValue: existing.resultJsonPath)
        _apiKey = State(initialValue: TranslatePrefs.apiKey(for: existing.id))
        _apiSecret = State(initialValue: TranslatePrefs.apiSecret(for: existing.id))
    }

    private var currentConfig: TranslateProviderConfig {
        TranslateProviderConfig(
            id: existing.id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            kind: existing.kind,
            enabled: existing.enabled,
            endpoint: endpoint,
            httpMethod: existing.kind == .customHttp ? httpMethod : "",
            headersJson: existing.kind == .customHttp ? headersJson : "",
            bodyTemplate: (existing.kind == .customHttp || translateKindHasModel(existing.kind)) ? bodyTemplate : "",
            resultJsonPath: existing.kind == .customHttp ? resultJsonPath : ""
        )
    }

    var body: some View {
        let canSave = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 12) {
            YYSheetHeader(title: existing.name, subtitle: translateKindShortTag(existing.kind), close: onClose)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    TranslateProviderFormCard(
                        kind: existing.kind,
                        name: $name,
                        endpoint: $endpoint,
                        httpMethod: $httpMethod,
                        headersJson: $headersJson,
                        bodyTemplate: $bodyTemplate,
                        resultJsonPath: $resultJsonPath,
                        apiKey: $apiKey,
                        apiSecret: $apiSecret,
                        onSubmit: { if canSave { save() } }
                    ) {
                        PanelButton(systemImage: "waveform.path.ecg", tint: YYColor.ok) {
                            Text("检查连接").foregroundStyle(YYColor.ok)
                            Spacer(minLength: 8)
                            switch ping {
                            case .busy:
                                ProgressView().controlSize(.mini)
                            case .ok(let ms):
                                SettingsPill(String(localized: "正常 · \(ms) ms"), tone: .ok)
                            case .failed(let msg):
                                Text(msg).font(.yy(size: PanelScale.k * 10.5)).foregroundStyle(YYColor.danger).lineLimit(2)
                            case .idle:
                                EmptyView()
                            }
                        } action: {
                            testConnection()
                        }
                    }
                    PanelCard {
                        PanelButton(systemImage: "checkmark", tint: YYColor.ok) {
                            Text("保存更改").foregroundStyle(YYColor.ok)
                        } action: {
                            guard canSave else { return }
                            save()
                        }
                        .opacity(canSave ? 1 : 0.55)
                    }
                    if let errorMsg {
                        Text(errorMsg).font(.yy(size: 11)).foregroundStyle(YYColor.danger).padding(.horizontal, 6)
                    }
                    PanelDestructive(String(localized: "移除 \(existing.name)")) {
                        try? core.removeTranslateProvider(id: existing.id)
                        TranslatePrefs.deleteCredentials(for: existing.id)
                        onSaved()
                    }
                }
                .padding(.top, 2)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, YYUI.s(16))
        .padding(.bottom, YYUI.s(16))
        .padding(.top, YYUI.sheetGrabberTop)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(YYColor.bg)
    }

    private func testConnection() {
        let cfg = currentConfig
        let creds = TranslateCredentials(apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines), apiSecret: apiSecret.trimmingCharacters(in: .whitespacesAndNewlines), bearerToken: "")
        ping = .busy
        Task {
            let res = await TranslateHttpClient.shared.execute(
                provider: cfg,
                credentials: creds,
                texts: ["Hello world"],
                sourceLang: "en",
                targetLang: "zh-Hans"
            )
            if res.ok, !res.translations.isEmpty {
                ping = .ok(res.latencyMs)
            } else {
                ping = .failed(res.errorMessage ?? String(localized: "连接失败"))
            }
        }
    }

    private func save() {
        do {
            let saved = try core.saveTranslateProvider(provider: currentConfig)
            TranslatePrefs.setApiKey(apiKey, for: saved.id)
            TranslatePrefs.setApiSecret(apiSecret, for: saved.id)
            onSaved()
        } catch {
            errorMsg = Library.message(for: error)
        }
    }
}
#endif
