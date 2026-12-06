import CryptoKit
import Foundation
import Security

/// WebDAV HTTP method for structured error branching (avoids guessing server messages).
nonisolated enum WebDAVMethod: String, Equatable, Sendable {
    case options = "OPTIONS"
    case propfind = "PROPFIND"
    case mkcol = "MKCOL"
    case get = "GET"
    case put = "PUT"
    case delete = "DELETE"
}

/// A user-confirmed leaf certificate pin scoped strictly to one `host:port`.
nonisolated struct PinnedCert: Equatable, Hashable, Sendable {
    let hostPort: String
    let sha256: String

    var host: String { PinnedTLS.extractHost(hostPort) }
    var shortFingerprint: String { PinnedTLS.shortFingerprint(sha256) }
}

/// Leaf certificate metadata presented to the user before explicit TOFU confirmation.
nonisolated struct CertInfo: Equatable, Hashable, Sendable {
    let hostPort: String
    let subject: String
    let issuer: String?
    let notAfter: Date?
    let sha256: String

    var formattedFingerprint: String { PinnedTLS.formatFingerprint(sha256) }
    var shortFingerprint: String { PinnedTLS.shortFingerprint(sha256) }
}

/// Single-connection TLS fingerprint pinning (TOFU) helpers shared by WebDAV Sync and Remote Libraries.
nonisolated enum PinnedTLS {
    static func normalizeSha256(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
        guard cleaned.count == 64, cleaned.unicodeScalars.allSatisfy({
            ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f")
        }) else { return nil }
        return cleaned
    }

    static func formatFingerprint(_ sha256: String) -> String {
        let norm = normalizeSha256(sha256) ?? sha256.uppercased()
        let chars = Array(norm.uppercased())
        return stride(from: 0, to: chars.count, by: 2).map { i in
            String(chars[i ..< min(i + 2, chars.count)])
        }.joined(separator: ":")
    }

    static func shortFingerprint(_ sha256: String) -> String {
        let full = formatFingerprint(sha256)
        return full.count > 23 ? String(full.prefix(23)) + "…" : full
    }

    static func canonicalHostPort(_ url: URL) -> String? {
        guard let rawHost = url.host()?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
              !rawHost.isEmpty else { return nil }
        let scheme = url.scheme?.lowercased() ?? ""
        let port: Int
        if let p = url.port, p > 0 {
            port = p
        } else if scheme == "https" {
            port = 443
        } else if scheme == "http" {
            port = 80
        } else {
            return nil
        }
        let host = rawHost.contains(":") && !rawHost.hasPrefix("[") ? "[\(rawHost)]" : rawHost
        return "\(host):\(port)"
    }

    static func extractHost(_ hostPort: String) -> String {
        let s = hostPort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("["), let end = s.firstIndex(of: "]") {
            return String(s[s.index(after: s.startIndex) ..< end])
        }
        if let first = s.firstIndex(of: ":"), first == s.lastIndex(of: ":") {
            return String(s[..<first])
        }
        return s
    }

    static func pinnedCert(hostPort: String?, sha256: String?) -> PinnedCert? {
        guard let normHash = normalizeSha256(sha256),
              let rawHost = hostPort?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawHost.isEmpty else { return nil }
        return PinnedCert(hostPort: rawHost, sha256: normHash)
    }

    static func sha256Hex(of cert: SecCertificate) -> String {
        let der = SecCertificateCopyData(cert) as Data
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8)
        let bb = Array(b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in 0 ..< ab.count { diff |= ab[i] ^ bb[i] }
        return diff == 0
    }

    static func certInfo(of cert: SecCertificate, hostPort: String) -> CertInfo {
        let subject = (SecCertificateCopySubjectSummary(cert) as String?)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CertInfo(
            hostPort: hostPort,
            subject: (subject?.isEmpty == false ? subject! : extractHost(hostPort)),
            issuer: issuerName(cert),
            notAfter: notAfter(cert),
            sha256: sha256Hex(of: cert)
        )
    }

    /// Extracts a short plain-text server diagnostic body; ignores HTML pages.
    static func extractServerDetail(_ data: Data, response: URLResponse?) -> String? {
        guard !data.isEmpty else { return nil }
        if let mime = (response as? HTTPURLResponse)?.mimeType?.lowercased(), mime.contains("html") {
            return nil
        }
        let raw = String(decoding: data.prefix(4096), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let lower = raw.lowercased()
        if lower.hasPrefix("<!doctype") || lower.hasPrefix("<html") { return nil }
        let collapsed = raw.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return collapsed.count > 140 ? String(collapsed.prefix(140)) + "…" : collapsed
    }

    static func notAfter(_ cert: SecCertificate) -> Date? {
        #if os(macOS)
        let keys = [kSecOIDX509V1ValidityNotAfter] as CFArray
        guard let values = SecCertificateCopyValues(cert, keys, nil) as? [CFString: Any],
              let entry = values[kSecOIDX509V1ValidityNotAfter] as? [CFString: Any],
              let n = entry[kSecPropertyKeyValue] as? NSNumber else { return nil }
        return Date(timeIntervalSinceReferenceDate: n.doubleValue)
        #else
        return nil
        #endif
    }

    private static func issuerName(_ cert: SecCertificate) -> String? {
        #if os(macOS)
        let keys = [kSecOIDX509V1IssuerName] as CFArray
        guard let values = SecCertificateCopyValues(cert, keys, nil) as? [CFString: Any],
              let entry = values[kSecOIDX509V1IssuerName] as? [CFString: Any],
              let pairs = entry[kSecPropertyKeyValue] as? [[CFString: Any]] else { return nil }
        let cn = pairs.first { ($0[kSecPropertyKeyLabel] as? String) == (kSecOIDCommonName as String) }?[kSecPropertyKeyValue] as? String
        if let cn, !cn.isEmpty { return cn }
        let org = pairs.first { ($0[kSecPropertyKeyLabel] as? String) == (kSecOIDOrganizationName as String) }?[kSecPropertyKeyValue] as? String
        return org?.isEmpty == false ? org : nil
        #else
        return nil
        #endif
    }

    static func evaluateServerTrust(
        _ challenge: URLAuthenticationChallenge,
        pinned: PinnedCert?,
        record: (_ leaf: SecCertificate, _ hostPort: String, _ matchedPin: Bool) -> Void
    ) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        let host = challenge.protectionSpace.host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let port = challenge.protectionSpace.port > 0 ? challenge.protectionSpace.port : 443
        let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        let hostPort = "\(formattedHost):\(port)"
        let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first

        guard let pinned else {
            if let leaf { record(leaf, hostPort, false) }
            return (.performDefaultHandling, nil)
        }

        // Standard system trust runs first.
        var trustError: CFError?
        if SecTrustEvaluateWithError(trust, &trustError) {
            if let leaf { record(leaf, hostPort, false) }
            return (.performDefaultHandling, nil)
        }

        guard let leaf else { return (.cancelAuthenticationChallenge, nil) }
        let actualSha256 = sha256Hex(of: leaf)
        let hostMatches = hostPort.lowercased() == pinned.hostPort.lowercased()
        let hashMatches = constantTimeEqual(actualSha256, pinned.sha256)
        if hostMatches && hashMatches {
            record(leaf, hostPort, true)
            return (.useCredential, URLCredential(trust: trust))
        }
        record(leaf, hostPort, false)
        return (.cancelAuthenticationChallenge, nil)
    }
}

/// 连接检查: the server, its certificate, the account, then the folder, one
/// after another. It stops at the first that fails and says how to put it right; the ones after
/// it are marked as not tested, so they don't look broken too.
struct WebDAVCheck: Equatable {
    enum Mark: Equatable { case ok, warn, bad, untested, running }

    struct Step: Equatable, Identifiable {
        var id: Int
        var title: String
        var note = ""
        var mark = Mark.untested
        /// The note is a code (HTTP 401), set in the monospaced face.
        var code = false
    }

    /// How to fix the step that failed: a bold line, then what to do with a path to tap through
    /// in the middle, then maybe a link, server detail, or an untrusted certificate to pin.
    struct Fix: Equatable {
        var headline: String
        var before: String
        var path: String?
        var after = ""
        var link: String?
        var url: URL?
        var serverDetail: String?
        var untrustedCert: CertInfo?
    }

    var steps: [Step] = [
        Step(id: 0, title: String(localized: "服务器连接")),
        Step(id: 1, title: String(localized: "证书有效")),
        Step(id: 2, title: String(localized: "账号验证")),
        Step(id: 3, title: String(localized: "目录读写权限")),
    ]
    /// After which step the fix goes.
    var fixAfter: Int?
    var fix: Fix?
    var finished: Date?
    var took: Duration = .zero

    var passed: Bool { finished != nil && !steps.contains { $0.mark == .bad } }
    var failed: Bool { steps.contains { $0.mark == .bad } }

    /// Runs the four steps against `account`, reporting each as it lands.
    static func run(_ account: Sync.WebDAVAccount, update: (WebDAVCheck) -> Void) async -> WebDAVCheck {
        var c = WebDAVCheck()
        let clock = ContinuousClock()
        let started = clock.now
        let folder = WebDAVFolder(account)
        let baseURL = folder.normalizedBase
        let host = baseURL.host() ?? ""
        let hostPort = PinnedTLS.canonicalHostPort(baseURL) ?? host
        let jianguo = host.localizedCaseInsensitiveContains("jianguoyun")
        let hadPinForHost = account.pinnedCert?.hostPort.lowercased() == hostPort.lowercased()

        // Ephemeral session ensures newly-pinned or removed certificates negotiate a fresh TLS handshake.
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        func done() -> WebDAVCheck {
            c.finished = Date()
            c.took = clock.now - started
            update(c)
            return c
        }
        func stop(at i: Int, _ title: String, _ note: String, code: Bool = false, _ fix: Fix) -> WebDAVCheck {
            c.steps[i].title = title
            c.steps[i].note = note
            c.steps[i].mark = .bad
            c.steps[i].code = code
            c.fixAfter = i
            c.fix = fix
            for j in (i + 1) ..< c.steps.count {
                c.steps[j].note = i == 0 ? String(localized: "跳过（需先连接服务器）") : i == 2 ? String(localized: "跳过（需先验证账号）") : String(localized: "待检测")
            }
            return done()
        }

        // 1 and 2: reach it at all, and see its certificate on the way.
        c.steps[0].mark = .running
        update(c)
        let peek = TrustPeek(pinned: account.pinnedCert)
        var probe = URLRequest(url: baseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        probe.httpMethod = "OPTIONS"
        let t0 = clock.now
        do {
            _ = try await session.data(for: probe, delegate: peek)
        } catch let e as URLError where Self.certificateCodes.contains(e.code) || (e.code == .cancelled && peek.leafInfo != nil) {
            c.steps[0].mark = .ok
            c.steps[0].note = "\(Self.ms(clock.now - t0)) ms"
            let certInfo = peek.leafInfo
            let (stepTitle, stepNote): (String, String) = switch e.code {
            case .serverCertificateHasBadDate: (String(localized: "证书已经过期"), String(localized: "已过期"))
            case .serverCertificateNotYetValid: (String(localized: "证书还没生效"), String(localized: "未生效"))
            default: hadPinForHost
                ? (String(localized: "服务器证书已变更"), String(localized: "指纹不一致"))
                : (String(localized: "证书不受信任"), String(localized: "自签名或未知机构"))
            }
            let headline = hadPinForHost
                ? String(localized: "这台服务器的证书和之前信任的不一致。")
                : String(localized: "此服务器的 HTTPS 证书不受系统信任。")
            let before = certInfo != nil
                ? String(localized: "若这是你自己部署的内网服务，核对下方 SHA-256 指纹后，可以仅对 \(hostPort) 信任这张证书；以后证书更换时会再次拦截确认。")
                : String(localized: "群晖、Nextcloud 这类自己搭的服务器，装一张受信任的证书（如 Let's Encrypt），或在局域网使用 http:// 地址。")
            return stop(at: 1, stepTitle, stepNote, Fix(headline: headline, before: before, untrustedCert: certInfo))
        } catch let e as URLError where e.code == .appTransportSecurityRequiresSecureConnection {
            return stop(at: 0, String(localized: "系统拦截了公网 http://"), "ATS", code: true, Fix(
                headline: String(localized: "iOS / macOS 仅允许局域网地址使用 http://。"),
                before: String(localized: "局域网内请使用内网 IP（如 192.168.x.x）或 .local 域名；公网域名或公网 IP 请配置 "),
                path: "https://",
                after: String(localized: "（自签名证书可在下方核对指纹后单主机信任）。")))
        } catch let e as URLError {
            let (title, note): (String, String) = switch e.code {
            case .notConnectedToInternet: (String(localized: "没有联网"), "")
            case .timedOut: (String(localized: "无法连接服务器"), String(localized: "超时"))
            case .cannotFindHost, .dnsLookupFailed: (String(localized: "找不到这个服务器"), host)
            default: (String(localized: "无法连接服务器"), "")
            }
            return stop(at: 0, title, note, Fix(
                headline: e.code == .notConnectedToInternet ? String(localized: "联上网再试。") : String(localized: "看看地址对不对。"),
                before: String(localized: "坚果云填 "), path: "https://dav.jianguoyun.com/dav/",
                after: String(localized: "；局域网服务支持 http://（OpenList / AList 填到具体网盘目录，如 http://地址:5244/dav/百度网盘/），出门在外要用外网能到的地址。")))
        } catch {
            return stop(at: 0, String(localized: "无法连接服务器"), "", Fix(headline: String(localized: "看看地址对不对。"), before: Library.message(for: error)))
        }
        c.steps[0].mark = .ok
        c.steps[0].note = "\(Self.ms(clock.now - t0)) ms"
        if baseURL.scheme?.lowercased() == "http" {
            c.steps[1].title = String(localized: "未加密（http）")
            c.steps[1].note = String(localized: "局域网可用 · 明文传输")
            c.steps[1].mark = .warn
        } else if peek.matchedPin {
            c.steps[1].title = String(localized: "已信任自定义证书")
            c.steps[1].note = peek.leafInfo?.shortFingerprint ?? String(localized: "已钉扎")
            c.steps[1].code = true
            c.steps[1].mark = .ok
        } else {
            c.steps[1].mark = .ok
            c.steps[1].note = peek.expiry.map { String(localized: "到 \(Calendar.current.component(.year, from: $0)) 年 \(Calendar.current.component(.month, from: $0)) 月") } ?? String(localized: "已验证")
        }
        c.steps[2].mark = .running
        update(c)

        // 3: the account and WebDAV endpoint (PROPFIND Depth: 0).
        let propBody = Data("""
        <?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>
        """.utf8)
        var login = folder.request(baseURL, "PROPFIND")
        login.setValue("0", forHTTPHeaderField: "Depth")
        login.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        login.httpBody = propBody
        login.timeoutInterval = 20
        let code: Int
        let propDetail: String?
        do {
            let (data, response) = try await session.data(for: login, delegate: peek)
            code = (response as? HTTPURLResponse)?.statusCode ?? 0
            propDetail = (200 ..< 300).contains(code) ? nil : PinnedTLS.extractServerDetail(data, response: response)
        } catch {
            return stop(at: 2, String(localized: "登录时断了"), Sync.message(for: error), Fix(headline: String(localized: "网络不稳，再试一次。"), before: ""))
        }
        switch code {
        case 200 ..< 300:
            c.steps[2].mark = .ok
            c.steps[2].note = account.user.isEmpty ? String(localized: "匿名") : account.user
        case 401, 403:
            return stop(at: 2, String(localized: "账号或密码不对"), "HTTP \(code)", code: true, jianguo
                ? Fix(headline: String(localized: "坚果云要用应用密码，不是登录密码。"),
                      before: String(localized: "在网页版打开 "), path: String(localized: "账户信息 › 安全选项 › 第三方应用管理"),
                      after: String(localized: "，添加一个应用，把生成的密码粘贴到上面。"),
                      link: String(localized: "打开坚果云网页版"), url: URL(string: "https://www.jianguoyun.com/d/account#safe"))
                : Fix(headline: String(localized: "再核对一遍账号、密码和权限。"),
                      before: String(localized: "开了两步验证的服务（Nextcloud、群晖）要建一个"), path: String(localized: "应用密码"),
                      after: String(localized: "来填；OpenList / AList 需在后台给该账号勾选「WebDAV 读取」和「WebDAV 管理」。"),
                      serverDetail: propDetail))
        case 404, 405:
            return stop(at: 2, String(localized: "这个地址不是 WebDAV 入口"), "PROPFIND \(code)", code: true, Fix(
                headline: String(localized: "地址最后那段多半不对，或服务器拦截了 WebDAV 请求。"),
                before: String(localized: "坚果云填 …/dav/；OpenList / AList 填 "),
                path: String(localized: "…/dav/网盘挂载名/"),
                after: String(localized: "（不能直接填网页首页）；Nextcloud 填 …/remote.php/dav/files/账号/；若有 Nginx/宝塔反代，请放行 PROPFIND / MKCOL / PUT。"),
                serverDetail: propDetail))
        default:
            return stop(at: 2, String(localized: "服务器回了 \(code)"), "HTTP \(code)", code: true, Fix(
                headline: String(localized: "服务器那边出了问题。"),
                before: String(localized: "过一会儿再试；一直这样的话，看看服务器的日志。"),
                serverDetail: propDetail))
        }
        c.steps[3].mark = .running
        update(c)

        // 4: make the folder (with MKCOL 405 disambiguation), write a probe file, take it away again.
        do {
            let segments = folder.folderSegments
            var sawFinalMkcol405 = false
            var mkcolDetail: String?
            if !segments.isEmpty {
                var current = baseURL
                for (index, seg) in segments.enumerated() {
                    current = current.appending(path: seg, directoryHint: .isDirectory)
                    var mk = folder.request(current, "MKCOL")
                    mk.timeoutInterval = 20
                    let (data, response) = try await session.data(for: mk, delegate: peek)
                    let mkCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                    let isLast = index == segments.count - 1
                    let detail = (200 ..< 300).contains(mkCode) ? nil : PinnedTLS.extractServerDetail(data, response: response)
                    if (200 ..< 300).contains(mkCode) { continue }
                    if mkCode == 405 {
                        if isLast {
                            sawFinalMkcol405 = true
                            mkcolDetail = detail
                        }
                        continue
                    }
                    if !isLast && (mkCode == 301 || mkCode == 403) { continue }
                    switch mkCode {
                    case 507:
                        return stop(at: 3, String(localized: "网盘满了"), "HTTP 507", code: true, Fix(
                            headline: String(localized: "腾出点空间再试。"),
                            before: String(localized: "语阅只放几个很小的同步文件，有几百 KB 就够。")))
                    case 409:
                        return stop(at: 3, String(localized: "上级目录不存在"), "MKCOL 409", code: true, Fix(
                            headline: String(localized: "无法逐级创建这个文件夹路径。"),
                            before: String(localized: "先在网盘里建好上级目录，或者把“文件夹”改成单层名字（如 yuyue）。"),
                            serverDetail: detail))
                    case 401, 403:
                        return stop(at: 3, String(localized: "没有创建文件夹的权限"), "MKCOL \(mkCode)", code: true, Fix(
                            headline: String(localized: "这个账号不能在这里新建文件夹。"),
                            before: String(localized: "在网盘或 OpenList / AList 后台给该账号开启「WebDAV 管理」和创建目录权限，或者先手动建好目标目录。"),
                            serverDetail: detail))
                    default:
                        return stop(at: 3, String(localized: "无法创建同步文件夹"), "MKCOL \(mkCode)", code: true, Fix(
                            headline: String(localized: "服务器拒绝创建文件夹（HTTP \(mkCode)）。"),
                            before: String(localized: "检查地址是否指向可写目录，以及服务端日志。"),
                            serverDetail: detail))
                    }
                }
            }

            if sawFinalMkcol405 {
                var verifyDir = folder.request(folder.dir, "PROPFIND")
                verifyDir.setValue("0", forHTTPHeaderField: "Depth")
                verifyDir.setValue("application/xml", forHTTPHeaderField: "Content-Type")
                verifyDir.httpBody = propBody
                verifyDir.timeoutInterval = 20
                let (vData, vResp) = try await session.data(for: verifyDir, delegate: peek)
                let vCode = (vResp as? HTTPURLResponse)?.statusCode ?? 0
                if !(200 ..< 300).contains(vCode) {
                    let vDetail = PinnedTLS.extractServerDetail(vData, response: vResp)
                    return stop(at: 3, String(localized: "无法创建同步文件夹"), "MKCOL 405", code: true, Fix(
                        headline: String(localized: "服务器拒绝在此路径创建文件夹（HTTP 405）。"),
                        before: String(localized: "若使用 OpenList / AList，不能直接建在虚拟根目录 /dav/ 下，请把地址填到已挂载的具体网盘目录（如 "),
                        path: String(localized: "…/dav/百度网盘/"),
                        after: String(localized: "），并在后台给账号开启「WebDAV 管理」和「创建目录」权限。"),
                        serverDetail: mkcolDetail ?? vDetail))
                }
            }

            let name = ".yuyue-check-\(UUID().uuidString.prefix(8))"
            let probeURL = folder.dir.appending(path: name, directoryHint: .notDirectory)
            var put = folder.request(probeURL, "PUT")
            put.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            put.httpBody = Data("ok".utf8)
            put.timeoutInterval = 20
            let (putData, putResp) = try await session.data(for: put, delegate: peek)
            let putCode = (putResp as? HTTPURLResponse)?.statusCode ?? 0
            if !(200 ..< 300).contains(putCode) {
                let putDetail = PinnedTLS.extractServerDetail(putData, response: putResp)
                switch putCode {
                case 507:
                    return stop(at: 3, String(localized: "网盘满了"), "HTTP 507", code: true, Fix(
                        headline: String(localized: "腾出点空间再试。"),
                        before: String(localized: "语阅只放几个很小的同步文件，有几百 KB 就够。")))
                case 405:
                    return stop(at: 3, String(localized: "无法写入文件"), "PUT 405", code: true, Fix(
                        headline: String(localized: "服务器拒绝向此目录写入文件（HTTP 405）。"),
                        before: String(localized: "若用 OpenList / AList：① 地址需指向具体挂载的网盘子目录（不能直接写进 "),
                        path: "/dav/",
                        after: String(localized: " 虚拟根目录）；② 后台账号需开启「WebDAV 管理」和上传权限；③ 若后端为百度网盘等网盘，查看 OpenList 日志确认是否底层写入失败；④ 若有反代，请放行 PUT。"),
                        serverDetail: putDetail))
                case 401, 403:
                    return stop(at: 3, String(localized: "文件夹没有写入权限"), "PUT \(putCode)", code: true, Fix(
                        headline: String(localized: "这个账号对这个文件夹没有写的权限。"),
                        before: String(localized: "换一个能写的文件夹，或者在网盘 / OpenList 后台给这个账号开启写入与「WebDAV 管理」权限。"),
                        serverDetail: putDetail))
                default:
                    return stop(at: 3, String(localized: "文件夹写不进去"), "PUT \(putCode)", code: true, Fix(
                        headline: String(localized: "写入测试文件失败（HTTP \(putCode)）。"),
                        before: String(localized: "检查目标目录是否可写，或查看服务器日志排查原因。"),
                        serverDetail: putDetail))
                }
            }
            _ = try? await session.data(for: folder.request(probeURL, "DELETE"), delegate: peek)
        } catch {
            return stop(at: 3, String(localized: "目录无写入权限"), Sync.message(for: error), Fix(headline: String(localized: "网络不稳，再试一次。"), before: ""))
        }
        c.steps[3].mark = .ok
        c.steps[3].note = "/" + account.folder.split(separator: "/").joined(separator: "/")
        return done()
    }

    nonisolated static let certificateCodes: Set<URLError.Code> = [
        .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
        .serverCertificateHasUnknownRoot, .secureConnectionFailed,
    ]

    static func ms(_ d: Duration) -> Int {
        Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
    }
}

/// Inspects the server's leaf certificate during TLS handshake, and optionally validates against a
/// user-approved single-host SHA-256 certificate pin when system CA verification fails.
final class TrustPeek: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let pinned: PinnedCert?
    private let lock = NSLock()
    private var notAfter: Date?
    private var capturedInfo: CertInfo?
    private var didMatchPin = false

    nonisolated init(pinned: PinnedCert? = nil) {
        self.pinned = pinned
    }

    nonisolated var expiry: Date? { lock.withLock { notAfter } }
    nonisolated var leafInfo: CertInfo? { lock.withLock { capturedInfo } }
    nonisolated var matchedPin: Bool { lock.withLock { didMatchPin } }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        PinnedTLS.evaluateServerTrust(challenge, pinned: pinned) { leaf, hostPort, matched in
            let date = PinnedTLS.notAfter(leaf)
            let info = PinnedTLS.certInfo(of: leaf, hostPort: hostPort)
            lock.withLock {
                notAfter = date
                capturedInfo = info
                if matched { didMatchPin = true }
            }
        }
    }
}
