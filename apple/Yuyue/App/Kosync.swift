import Foundation
import YuyueCore

/// Orthogonal KOReader Progress Sync (KOSync API v1) companion service.
///
/// Works standalone or alongside Yuyue's primary library sync (iCloud / WebDAV / S3 / Google Drive)
/// so users can unify reading progress with BookOrbit (`/api/v1/koreader`), KOReader devices
/// (`sync.koreader.rocks` / self-hosted), Komga (`/koreader`), BookLore, or Calibre-Web.
@Observable
final class KosyncSync {
    enum State: Equatable {
        case idle
        case syncing
        case failed(String)
    }

    enum Preset: String, CaseIterable, Identifiable {
        case bookorbit, koreader, komga, custom

        var id: String { rawValue }

        var short: String {
            switch self {
            case .bookorbit: "BookOrbit"
            case .koreader: "KOReader"
            case .komga: "Komga"
            case .custom: String(localized: "自定义")
            }
        }

        var subtitle: String {
            switch self {
            case .bookorbit: "/api/v1/koreader"
            case .koreader: "sync.koreader.rocks"
            case .komga: "/koreader"
            case .custom: "BookLore / Calibre-Web"
            }
        }

        var defaultURL: String {
            switch self {
            case .koreader: "https://sync.koreader.rocks"
            case .bookorbit, .komga, .custom: ""
            }
        }

        var urlPlaceholder: String {
            switch self {
            case .bookorbit: "https://books.example.com/api/v1/koreader"
            case .koreader: "https://sync.koreader.rocks"
            case .komga: "https://komga.example.com/koreader"
            case .custom: "https://kosync.example.com"
            }
        }

        var userPlaceholder: String {
            switch self {
            case .komga: String(localized: "Komga API 密钥")
            case .bookorbit: String(localized: "BookOrbit KOReader 用户名")
            case .koreader, .custom: String(localized: "用户名")
            }
        }

        var passwordPlaceholder: String {
            switch self {
            case .komga: String(localized: "可留空（Komga 仅校验 API 密钥）")
            case .bookorbit: String(localized: "BookOrbit KOReader 密码")
            case .koreader, .custom: String(localized: "密码")
            }
        }

        var hint: String {
            switch self {
            case .bookorbit:
                String(localized: "在 BookOrbit 设置 → KOReader 创建同步凭据，地址填到 /api/v1/koreader；已用 OPDS 导入的书会自动按文件内容匹配。")
            case .koreader:
                String(localized: "使用 KOReader 进度同步账号（官方 sync.koreader.rocks 或自建服务），与 Kindle / Kobo / 墨水屏互通进度。")
            case .komga:
                String(localized: "请为 Komga 账号开启 KOREADER_SYNC 权限并生成 API 密钥，填入「用户名」，密码可留空。")
            case .custom:
                String(localized: "支持任意兼容 KOReader Sync API v1 的服务端（BookLore、Calibre-Web、自建 kosync 等，支持局域网 http://）。")
            }
        }

        static func detect(url: String) -> Preset {
            let lower = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lower.contains("sync.koreader.rocks") { return .koreader }
            if lower.contains("/api/v1/koreader") { return .bookorbit }
            if lower.hasSuffix("/koreader") || lower.contains("/koreader/") { return .komga }
            return .custom
        }
    }

    nonisolated struct Account: Equatable, Sendable {
        var serverURL: String
        var username: String
        var password: String
        var deviceName: String
        var matchMode: KosyncMatchMode = .binary

        var coreConfig: KosyncConfig {
            KosyncConfig(
                serverUrl: serverURL,
                username: username,
                password: password,
                deviceName: deviceName,
                matchMode: matchMode
            )
        }
    }

    nonisolated enum Keys {
        static let enabled = "kosync.enabled"
        static let serverURL = "kosync.serverURL"
        static let username = "kosync.username"
        static let password = "kosync.password"
        static let deviceName = "kosync.deviceName"
        static let matchMode = "kosync.matchMode"
        static let lastSynced = "kosync.lastSynced"
    }

    private(set) var state = State.idle
    private(set) var isOn = false
    private(set) var lastSynced: Date?
    private(set) var account: Account?
    private(set) var targetRevision = 0

    nonisolated static let foregroundMinInterval: TimeInterval = 2 * 60
    nonisolated static let batchCandidateLimit: UInt32 = 30

    @ObservationIgnored private let core: YuyueCore
    @ObservationIgnored var changed: (() -> Void)?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var pendingRun = false
    @ObservationIgnored private var pendingForce = false
    @ObservationIgnored private var singleBookTasks: [String: Task<Void, Never>] = [:]

    init(core: YuyueCore) {
        self.core = core
        lastSynced = UserDefaults.standard.object(forKey: Keys.lastSynced) as? Date
        reloadAccount()
    }

    static func matchModeKey(_ mode: KosyncMatchMode) -> String {
        mode == .filename ? "filename" : "binary"
    }

    static func parseMatchMode(_ raw: String?) -> KosyncMatchMode {
        raw == "filename" ? .filename : .binary
    }

    static func defaultDeviceName() -> String {
        Library.deviceName
    }

    /// Finds the first saved OPDS remote library whose URL maps cleanly to a KOSync endpoint (e.g. BookOrbit, Komga).
    nonisolated static func suggestServer(from sources: [RemoteSource]) -> (sourceName: String, serverURL: String)? {
        for source in sources where source.kind == .opds {
            if let inferred = kosyncInferServerFromOpds(opdsUrl: source.url.absoluteString) {
                return (source.name, inferred)
            }
        }
        return nil
    }

    var hostSummary: String {
        guard let account else { return "" }
        if let u = URL(string: account.serverURL), let host = u.host(), !host.isEmpty {
            return host
        }
        return account.serverURL
    }

    private func reloadAccount() {
        let d = UserDefaults.standard
        let enabled = d.bool(forKey: Keys.enabled)
        let url = d.string(forKey: Keys.serverURL) ?? ""
        let user = d.string(forKey: Keys.username) ?? ""
        if !url.isEmpty, !user.isEmpty {
            let pass = Keychain.read(Keys.password) ?? ""
            let dev = d.string(forKey: Keys.deviceName).flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultDeviceName()
            let mode = Self.parseMatchMode(d.string(forKey: Keys.matchMode))
            account = Account(serverURL: url, username: user, password: pass, deviceName: dev, matchMode: mode)
            isOn = enabled
        } else {
            account = nil
            isOn = false
        }
    }

    /// Verifies credentials (`GET /users/auth`) via `yuyue-core` request construction.
    func testConnection(_ draft: Account) async throws -> Account {
        let normalizedURL = try kosyncNormalizeServerUrl(raw: draft.serverURL)
        let normalized = Account(
            serverURL: normalizedURL,
            username: draft.username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: draft.password,
            deviceName: draft.deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? Self.defaultDeviceName()
                : draft.deviceName.trimmingCharacters(in: .whitespacesAndNewlines),
            matchMode: draft.matchMode
        )
        let req = try kosyncBuildAuthRequest(config: normalized.coreConfig)
        _ = try await Self.execute(req, timeout: 15)
        return normalized
    }

    /// Tests credentials, saves configuration, enables KOSync, and runs an initial sync.
    func connect(_ draft: Account) async throws {
        let verified = try await testConnection(draft)
        save(verified, enabled: true)
        syncAll(force: false)
    }

    func save(_ account: Account, enabled: Bool) {
        let d = UserDefaults.standard
        d.set(enabled, forKey: Keys.enabled)
        d.set(account.serverURL, forKey: Keys.serverURL)
        d.set(account.username, forKey: Keys.username)
        d.set(account.deviceName, forKey: Keys.deviceName)
        d.set(Self.matchModeKey(account.matchMode), forKey: Keys.matchMode)
        Keychain.write(Keys.password, account.password)
        self.account = account
        self.isOn = enabled
        self.state = .idle
        targetRevision &+= 1
    }

    func disable() {
        running?.cancel()
        running = nil
        for task in singleBookTasks.values { task.cancel() }
        singleBookTasks.removeAll()
        UserDefaults.standard.set(false, forKey: Keys.enabled)
        isOn = false
        state = .idle
        targetRevision &+= 1
    }

    func onForeground() {
        guard isOn, running == nil else { return }
        if let last = lastSynced, Date().timeIntervalSince(last) < Self.foregroundMinInterval {
            return
        }
        syncAll(force: false)
    }

    func pushIfDirty() {
        guard isOn else { return }
        syncAll(force: false)
    }

    /// Pulls remote KOSync progress for a single book (e.g. on book open or right after OPDS import).
    func pullBook(_ bookID: String) {
        guard isOn, let account else { return }
        singleBookTasks[bookID]?.cancel()
        let core = core
        singleBookTasks[bookID] = Task { [weak self] in
            defer { self?.singleBookTasks.removeValue(forKey: bookID) }
            do {
                let applied = try await Self.pullOne(core: core, account: account, bookID: bookID)
                if applied {
                    self?.changed?()
                }
            } catch {
                // Single-book background pull fails silently unless user initiates manual sync.
            }
        }
    }

    /// Pushes local reading progress for a single book immediately (e.g. when closing a reader).
    func pushBook(_ bookID: String) {
        guard isOn, let account else { return }
        let core = core
        Task { [weak self] in
            do {
                _ = try await Self.pushOne(core: core, account: account, bookID: bookID, force: false)
                self?.lastSynced = Date()
                UserDefaults.standard.set(self?.lastSynced, forKey: Keys.lastSynced)
            } catch {
                // Next foreground/manual sync retries cleanly.
            }
        }
    }

    /// Syncs recently read & dirty books (pull then push), halting on auth/rate-limit errors.
    func syncAll(force: Bool = false) {
        guard isOn, let activeAccount = account else { return }
        if running != nil {
            pendingRun = true
            if force { pendingForce = true }
            return
        }
        let core = core
        var nextForce = force
        running = Task { [weak self] in
            defer {
                self?.pendingRun = false
                self?.pendingForce = false
                self?.running = nil
            }
            while !Task.isCancelled {
                guard let self, self.isOn, let acc = self.account ?? Optional(activeAccount) else { break }
                let runForce = nextForce
                self.state = .syncing
                do {
                    let applied = try await Self.syncBatch(core: core, account: acc, force: runForce)
                    self.lastSynced = Date()
                    UserDefaults.standard.set(self.lastSynced, forKey: Keys.lastSynced)
                    self.state = .idle
                    if applied > 0 {
                        self.changed?()
                    }
                } catch is CancellationError {
                    self.state = .idle
                } catch {
                    self.state = .failed(Self.message(for: error))
                }
                if self.pendingRun && self.isOn && !Task.isCancelled {
                    nextForce = self.pendingForce
                    self.pendingRun = false
                    self.pendingForce = false
                } else {
                    break
                }
            }
        }
    }

    // MARK: - Transport (nonisolated)

    nonisolated enum KosyncHttpError: LocalizedError, Sendable {
        case http(status: Int, kind: KosyncErrorKind)
        case invalidURL(String)

        var errorDescription: String? {
            KosyncSync.message(for: self)
        }
    }

    nonisolated static func makeURLRequest(_ spec: KosyncRequest, timeout: TimeInterval) throws -> URLRequest {
        guard let url = URL(string: spec.url) else {
            throw KosyncHttpError.invalidURL(spec.url)
        }
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        r.httpMethod = spec.method
        for h in spec.headers {
            r.setValue(h.value, forHTTPHeaderField: h.name)
        }
        if let body = spec.body {
            r.httpBody = Data(body.utf8)
        }
        return r
    }

    @concurrent nonisolated static func execute(_ spec: KosyncRequest, timeout: TimeInterval = 20) async throws -> (Int, String) {
        let req = try makeURLRequest(spec, timeout: timeout)
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(decoding: data, as: UTF8.self)
        guard (200 ..< 300).contains(status) else {
            let kind = kosyncClassifyHttpError(status: UInt16(clamping: max(0, status)), body: text)
            throw KosyncHttpError.http(status: status, kind: kind)
        }
        return (status, text)
    }

    @concurrent nonisolated static func pullOne(core: YuyueCore, account: Account, bookID: String) async throws -> Bool {
        guard let doc = try core.kosyncBookHash(bookId: bookID, mode: account.matchMode) else {
            return false
        }
        let req = try kosyncBuildGetRequest(config: account.coreConfig, document: doc)
        let text: String
        do {
            (_, text) = try await execute(req)
        } catch KosyncHttpError.http(_, .notFound) {
            return false
        }
        guard let remote = try kosyncParseProgressResponse(body: text) else {
            return false
        }
        let outcome = try core.kosyncApplyPull(bookId: bookID, remote: remote)
        return outcome.status == .applied
    }

    @concurrent nonisolated static func pushOne(core: YuyueCore, account: Account, bookID: String, force: Bool) async throws -> Bool {
        guard let payload = try core.kosyncPreparePush(
            bookId: bookID,
            mode: account.matchMode,
            deviceName: account.deviceName,
            force: force
        ) else {
            return false
        }
        let req = try kosyncBuildPutRequest(config: account.coreConfig, payload: payload)
        let text: String
        do {
            (_, text) = try await execute(req)
        } catch KosyncHttpError.http(_, .notFound) {
            // BookOrbit returns 404 for local books that don't exist in the remote library; skip cleanly.
            return false
        }
        let serverTs = (try? kosyncParsePutResponse(body: text)) ?? 0
        try core.kosyncMarkPushed(
            bookId: bookID,
            document: payload.document,
            section: payload.section,
            sentence: payload.sentence,
            serverTimestamp: serverTs
        )
        return true
    }

    @concurrent nonisolated static func syncBatch(core: YuyueCore, account: Account, force: Bool) async throws -> Int {
        let candidates = try core.kosyncSyncCandidates(limit: batchCandidateLimit)
        var appliedCount = 0
        for bookID in candidates {
            try Task.checkCancellation()
            do {
                if try await pullOne(core: core, account: account, bookID: bookID) {
                    appliedCount += 1
                }
                _ = try await pushOne(core: core, account: account, bookID: bookID, force: force)
            } catch let err as KosyncHttpError {
                switch err {
                case .http(_, .unauthorized), .http(_, .forbidden), .http(_, .rateLimited), .http(_, .preconditionFailed):
                    throw err
                default:
                    continue
                }
            }
        }
        return appliedCount
    }

    nonisolated static func message(for error: Error) -> String {
        if let err = error as? KosyncHttpError {
            switch err {
            case .invalidURL:
                return String(localized: "服务器地址格式有误")
            case .http(let status, let kind):
                switch kind {
                case .unauthorized:
                    return String(localized: "用户名或密码（API 密钥）有误（HTTP 401）")
                case .forbidden:
                    return String(localized: "该账号未开启 KOReader 进度同步权限（HTTP 403）")
                case .notFound:
                    return String(localized: "未找到同步接口，请检查地址路径（如 /api/v1/koreader 或 /koreader）")
                case .preconditionFailed:
                    return String(localized: "服务端拒绝了同步协议版本（HTTP 412）")
                case .rateLimited:
                    return String(localized: "请求过于频繁，请稍后再试（HTTP 429）")
                case .serverError:
                    return String(localized: "同步服务器内部错误（HTTP \(status)），请稍后重试")
                case .invalidResponse, .other:
                    return String(localized: "同步服务器返回错误（HTTP \(status)）")
                }
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return String(localized: "当前未连接网络")
            case .timedOut:
                return String(localized: "连接同步服务器超时")
            case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost:
                return String(localized: "无法连接同步服务器，请检查地址与网络")
            default:
                break
            }
        }
        if let coreError = error as? CoreError {
            if case .Invalid(let detail) = coreError, !detail.isEmpty {
                return detail
            }
        }
        return error.localizedDescription
    }
}
