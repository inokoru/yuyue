import AuthenticationServices
import CryptoKit
import Foundation
import YuyueCore

/// 同步 · OneDrive: stores devices' sync files inside the user's personal OneDrive app folder
/// (`special/approot`, mapped to `Apps/<AppName>` under `Files.ReadWrite.AppFolder`).
/// Signing in happens once via `ASWebAuthenticationSession` (OAuth 2.0 + PKCE); only the refresh
/// token (in Keychain) and account email (for display) are kept on device.
nonisolated enum OneDriveAuth {
    static let redirectScheme = "app.yuyue.onedrive"
    static let redirectURI = "app.yuyue.onedrive://auth"
    static let scope = "Files.ReadWrite.AppFolder offline_access User.Read"
    static let tokenURL = URL(string: "https://login.microsoftonline.com/consumers/oauth2/v2.0/token")!
    static let simpleUploadLimit: Int64 = 4_000_000
    static let defaultChunkSize: UInt64 = 3_276_800

    /// Microsoft Entra ID Application (client) ID injected via `ONEDRIVE_CLIENT_ID` at build time.
    /// Until registered, 同步 · OneDrive stays cleanly disabled as 即将支持.
    static var clientID: String? {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "YYOneDriveClientID") as? String,
           let normalized = onedriveNormalizeClientId(raw: raw) {
            return normalized
        }
        #if os(macOS)
        let env = ProcessInfo.processInfo.environment
        for key in ["YY_ONEDRIVE_CLIENT_ID", "YUYUE_ONEDRIVE_CLIENT_ID"] {
            if let raw = env[key], let normalized = onedriveNormalizeClientId(raw: raw) {
                return normalized
            }
        }
        #endif
        return nil
    }

    /// Opens Microsoft's sign-in sheet (`authenticate`, from SwiftUI's `webAuthenticationSession`)
    /// and exchanges the PKCE authorization code for a refresh token.
    static func signIn(authenticate: (URL, String) async throws -> URL) async throws -> String {
        guard let clientID else { throw SyncError.oneDriveNotRegistered }
        let verifier = random(48)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = random(16)
        let authURLString = try onedriveAuthorizeUrl(
            clientId: clientID,
            redirectUri: redirectURI,
            codeChallenge: challenge,
            state: state
        )
        guard let authURL = URL(string: authURLString) else { throw SyncError.oneDriveSignInFailed }

        let back = try await authenticate(authURL, redirectScheme)
        let items = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let err = items.first(where: { $0.name == "error" })?.value {
            if err == "access_denied" { throw CancellationError() }
            throw SyncError.oneDriveSignInFailed
        }
        guard items.first(where: { $0.name == "state" })?.value == state else {
            throw SyncError.oneDriveSignInFailed
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw SyncError.oneDriveSignInFailed
        }
        let reply = try await exchangeToken([
            "client_id": clientID,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI,
            "scope": scope,
        ])
        guard let refresh = reply.refresh_token, !refresh.isEmpty else {
            throw SyncError.oneDriveSignInFailed
        }
        OneDriveSession.shared.took(reply)
        return refresh
    }

    /// Refreshes the short-lived Graph access token, persisting any rotated refresh token.
    static func refresh(_ refreshToken: String) async throws -> TokenReply {
        guard let clientID else { throw SyncError.oneDriveNotRegistered }
        let reply = try await exchangeToken([
            "client_id": clientID,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token",
            "scope": scope,
        ])
        if let rotated = reply.refresh_token, !rotated.isEmpty, rotated != refreshToken {
            Keychain.write(Sync.oneDriveRefreshKey, rotated)
        }
        return reply
    }

    struct TokenReply: Decodable, Sendable {
        let access_token: String
        let expires_in: Double
        let refresh_token: String?
    }

    private static func exchangeToken(_ form: [String: String]) async throws -> TokenReply {
        var r = URLRequest(url: tokenURL, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(form.map { "\($0.key)=\($0.value.oneDriveFormEncoded)" }.joined(separator: "&").utf8)
        let (data, response) = try await URLSession.shared.data(for: r)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(status) else {
            let parsed = onedriveParseError(status: UInt16(clamping: status), body: String(decoding: data, as: UTF8.self))
            if parsed.kind == .signedOut || status == 400 || status == 401 {
                throw SyncError.oneDriveSignedOut
            }
            throw SyncError.oneDrive(parsed)
        }
        return try JSONDecoder().decode(TokenReply.self, from: data)
    }

    private static func random(_ bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        return Data(b).base64URL
    }
}

/// Cached Graph access token in memory for the current OneDrive session.
nonisolated final class OneDriveSession: Sendable {
    static let shared = OneDriveSession()
    private struct State: Sendable {
        var access: String?
        var expires = Date.distantPast
    }
    private let state = Mutex(State())

    func took(_ reply: OneDriveAuth.TokenReply) {
        state.withLock {
            $0.access = reply.access_token
            $0.expires = Date().addingTimeInterval(max(60, reply.expires_in - 60))
        }
    }

    func forget() {
        state.withLock {
            $0.access = nil
            $0.expires = .distantPast
        }
    }

    func token(force: Bool = false) async throws -> String {
        if !force, let cached = state.withLock({ $0.access != nil && Date() < $0.expires ? $0.access : nil }) {
            return cached
        }
        guard let refresh = Keychain.read(Sync.oneDriveRefreshKey), !refresh.isEmpty else {
            throw SyncError.oneDriveSignedOut
        }
        let reply = try await OneDriveAuth.refresh(refresh)
        took(reply)
        return reply.access_token
    }
}

/// Microsoft Graph `special/approot` folder implementing `SyncFolder`.
nonisolated struct OneDriveFolder: SyncFolder {
    private static let defaultGraphBase = "https://graph.microsoft.com/v1.0"
    private let graphBaseOverride: String?
    private let tokenProvider: (@Sendable (Bool) async throws -> String)?
    private let chunkSize: UInt64

    init(
        graphBaseOverride: String? = nil,
        tokenProvider: (@Sendable (Bool) async throws -> String)? = nil,
        chunkSize: UInt64 = OneDriveAuth.defaultChunkSize
    ) {
        self.graphBaseOverride = graphBaseOverride?.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.tokenProvider = tokenProvider
        self.chunkSize = chunkSize
    }

    private func resolveToken(force: Bool) async throws -> String {
        if let tokenProvider { return try await tokenProvider(force) }
        return try await OneDriveSession.shared.token(force: force)
    }

    private func graphURL(_ raw: String) throws -> URL {
        let rewritten: String
        if let override = graphBaseOverride, raw.hasPrefix(Self.defaultGraphBase) {
            rewritten = override + raw.dropFirst(Self.defaultGraphBase.count)
        } else {
            rewritten = raw
        }
        guard let url = URL(string: rewritten) else { throw URLError(.badURL) }
        return url
    }

    /// Touches `special/approot` so OneDrive lazily creates the app folder and validates the token.
    func prepare() async throws {
        let url = try graphURL("\(Self.defaultGraphBase)/me/drive/special/approot?$select=id")
        _ = try await send(URLRequest(url: url))
    }

    func list() async throws -> [String: String] {
        var out: [String: String] = [:]
        var nextLink: String?
        for _ in 0 ..< 500 {
            try Task.checkCancellation()
            let url = try graphURL(onedriveChildrenUrl(nextLink: nextLink))
            let data = try await send(URLRequest(url: url))
            let page = try onedriveParseList(json: String(decoding: data, as: UTF8.self))
            for item in page.items {
                out[item.name] = item.tag
            }
            guard let next = page.nextLink, !next.isEmpty, next != nextLink else { break }
            nextLink = next
        }
        return out
    }

    func read(_ name: String) async throws -> Data {
        let url = try graphURL(try onedriveItemUrl(name: name, suffix: "/content"))
        return try await send(URLRequest(url: url))
    }

    func write(_ name: String, _ data: Data) async throws {
        if Int64(data.count) > OneDriveAuth.simpleUploadLimit {
            let temp = FileManager.default.temporaryDirectory.appending(path: "yuyue-od-\(UUID().uuidString)")
            try data.write(to: temp, options: .atomic)
            defer { try? FileManager.default.removeItem(at: temp) }
            try await upload(name, from: temp)
            return
        }
        let url = try graphURL(try onedriveItemUrl(name: name, suffix: "/content"))
        var r = URLRequest(url: url)
        r.httpMethod = "PUT"
        r.setValue(Self.type(of: name), forHTTPHeaderField: "Content-Type")
        r.httpBody = data
        _ = try await send(r)
    }

    /// Uploads small files (`<= 4 MB`) directly via `PUT .../content`, and larger files via
    /// Microsoft Graph's 320 KiB-aligned resumable upload session.
    func upload(_ name: String, from file: URL) async throws {
        let size = ((try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.size] as? NSNumber)?.int64Value) ?? 0
        if size <= OneDriveAuth.simpleUploadLimit {
            let url = try graphURL(try onedriveItemUrl(name: name, suffix: "/content"))
            var r = URLRequest(url: url, timeoutInterval: 600)
            r.httpMethod = "PUT"
            r.setValue(Self.type(of: name), forHTTPHeaderField: "Content-Type")
            for attempt in 0 ..< 2 {
                r.setValue("Bearer \(try await resolveToken(force: attempt > 0))", forHTTPHeaderField: "Authorization")
                let (data, response) = try await URLSession.shared.upload(for: r, fromFile: file)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 401, attempt == 0 { continue }
                guard (200 ..< 300).contains(status) else {
                    throw Self.apiError(status: status, data: data)
                }
                return
            }
            throw SyncError.oneDriveSignedOut
        }

        let sessionURL = try graphURL(try onedriveItemUrl(name: name, suffix: "/createUploadSession"))
        var createReq = URLRequest(url: sessionURL)
        createReq.httpMethod = "POST"
        createReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        createReq.httpBody = Data(#"{"item":{"@microsoft.graph.conflictBehavior":"replace"}}"#.utf8)
        let sessionData = try await send(createReq)
        let uploadURLString = try onedriveParseUploadSession(json: String(decoding: sessionData, as: UTF8.self))
        let uploadURL = try graphURL(uploadURLString)

        let ranges = onedriveUploadRanges(fileSize: UInt64(size), chunkSize: chunkSize)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }

        for range in ranges {
            try Task.checkCancellation()
            try handle.seek(toOffset: range.start)
            let length = Int(range.endInclusive - range.start + 1)
            let chunk = try handle.read(upToCount: length) ?? Data()
            var put = URLRequest(url: uploadURL, timeoutInterval: 600)
            put.httpMethod = "PUT"
            put.setValue(range.contentRange, forHTTPHeaderField: "Content-Range")
            put.setValue("\(chunk.count)", forHTTPHeaderField: "Content-Length")
            put.httpBody = chunk
            // Graph upload sessions are pre-authenticated; omit Authorization header per Microsoft docs.
            let (data, response) = try await URLSession.shared.data(for: put)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(status) else {
                throw Self.apiError(status: status, data: data)
            }
        }
    }

    func download(_ name: String, to file: URL) async throws {
        let url = try graphURL(try onedriveItemUrl(name: name, suffix: "/content"))
        var r = URLRequest(url: url, timeoutInterval: 600)
        for attempt in 0 ..< 2 {
            r.setValue("Bearer \(try await resolveToken(force: attempt > 0))", forHTTPHeaderField: "Authorization")
            let (temp, response) = try await URLSession.shared.download(for: r)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, attempt == 0 {
                try? FileManager.default.removeItem(at: temp)
                continue
            }
            guard (200 ..< 300).contains(status) else {
                let errData = try? Data(contentsOf: temp)
                try? FileManager.default.removeItem(at: temp)
                throw Self.apiError(status: status, data: errData)
            }
            try Self.place(temp, at: file)
            return
        }
        throw SyncError.oneDriveSignedOut
    }

    func email() async -> String? {
        guard let url = try? graphURL("\(Self.defaultGraphBase)/me?$select=mail,userPrincipalName"),
              let data = try? await send(URLRequest(url: url)) else { return nil }
        return onedriveParseUserEmail(json: String(decoding: data, as: UTF8.self))
    }

    private func send(_ request: URLRequest) async throws -> Data {
        var r = request
        r.timeoutInterval = max(r.timeoutInterval, 60)
        for attempt in 0 ..< 2 {
            r.setValue("Bearer \(try await resolveToken(force: attempt > 0))", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: r)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, attempt == 0 { continue }
            guard (200 ..< 300).contains(status) else {
                throw Self.apiError(status: status, data: data)
            }
            return data
        }
        throw SyncError.oneDriveSignedOut
    }

    private static func apiError(status: Int, data: Data?) -> SyncError {
        let body = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let parsed = onedriveParseError(status: UInt16(clamping: status), body: body)
        if parsed.kind == .signedOut {
            OneDriveSession.shared.forget()
            return .oneDriveSignedOut
        }
        return .oneDrive(parsed)
    }
}

private nonisolated extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private nonisolated extension String {
    var oneDriveFormEncoded: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}
