import Foundation
import YuyueCore

// MARK: - S3 Folder (AWS Signature Version 4)

/// S3-compatible object storage (Cloudflare R2, MinIO, Aliyun OSS, Tencent COS, AWS S3, Backblaze B2…):
/// flat objects under `<prefix>/<name>` signed by `yuyue-core` (`s3.rs`).
nonisolated struct S3Folder: SyncFolder {
    let account: Sync.S3Account

    init(_ account: Sync.S3Account) {
        self.account = account
    }

    func prepare() async throws {
        let signed = try s3SignList(
            config: account.coreConfig,
            continuationToken: nil,
            maxKeys: 1,
            timestampUnixSecs: 0
        )
        _ = try await send(signed, timeout: 20)
    }

    func list() async throws -> [String: String] {
        var out: [String: String] = [:]
        var token: String?
        for _ in 0 ..< 500 {
            try Task.checkCancellation()
            let signed = try s3SignList(
                config: account.coreConfig,
                continuationToken: token,
                maxKeys: 1000,
                timestampUnixSecs: 0
            )
            let data = try await send(signed, timeout: 60)
            let xml = String(decoding: data, as: UTF8.self)
            let page = try s3ParseList(xml: xml, prefix: account.prefix)
            for item in page.items {
                out[item.name] = item.tag
            }
            guard let next = page.nextContinuationToken, !next.isEmpty, next != token else {
                break
            }
            token = next
        }
        return out
    }

    func read(_ name: String) async throws -> Data {
        let signed = try s3SignObject(
            config: account.coreConfig,
            method: "GET",
            name: name,
            payloadSha256Hex: "",
            timestampUnixSecs: 0
        )
        return try await send(signed, timeout: 60)
    }

    func write(_ name: String, _ data: Data) async throws {
        let sha = s3Sha256Hex(data: data)
        let signed = try s3SignObject(
            config: account.coreConfig,
            method: "PUT",
            name: name,
            payloadSha256Hex: sha,
            timestampUnixSecs: 0
        )
        var r = try makeRequest(signed, timeout: 60)
        r.setValue(Self.type(of: name), forHTTPHeaderField: "Content-Type")
        r.httpBody = data
        _ = try await sendRequest(r)
    }

    func upload(_ name: String, from file: URL) async throws {
        let sha = try s3Sha256FileHex(path: file.path(percentEncoded: false))
        let signed = try s3SignObject(
            config: account.coreConfig,
            method: "PUT",
            name: name,
            payloadSha256Hex: sha,
            timestampUnixSecs: 0
        )
        var r = try makeRequest(signed, timeout: 600)
        r.setValue(Self.type(of: name), forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: r, fromFile: file)
        try Self.check(response, body: data)
    }

    func download(_ name: String, to file: URL) async throws {
        let signed = try s3SignObject(
            config: account.coreConfig,
            method: "GET",
            name: name,
            payloadSha256Hex: "",
            timestampUnixSecs: 0
        )
        let r = try makeRequest(signed, timeout: 600)
        let (temp, response) = try await URLSession.shared.download(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(code) else {
            let errData = (try? Data(contentsOf: temp)).flatMap { $0.count <= 65_536 ? $0 : nil }
            try? FileManager.default.removeItem(at: temp)
            try Self.check(response, body: errData)
            return
        }
        try Self.place(temp, at: file)
    }

    func delete(_ name: String) async throws {
        let signed = try s3SignObject(
            config: account.coreConfig,
            method: "DELETE",
            name: name,
            payloadSha256Hex: "",
            timestampUnixSecs: 0
        )
        _ = try await send(signed, timeout: 20)
    }

    func makeRequest(_ signed: S3SignedRequest, timeout: TimeInterval) throws -> URLRequest {
        guard let url = URL(string: signed.url) else {
            throw SyncError.s3(status: 0, code: "InvalidURI", message: signed.url)
        }
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        r.httpMethod = signed.method
        for header in signed.headers {
            r.setValue(header.value, forHTTPHeaderField: header.name)
        }
        return r
    }

    private func send(_ signed: S3SignedRequest, timeout: TimeInterval) async throws -> Data {
        try await sendRequest(try makeRequest(signed, timeout: timeout))
    }

    private func sendRequest(_ r: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: r)
        try Self.check(response, body: data)
        return data
    }

    static func check(_ response: URLResponse, body: Data?) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(code) else {
            let parsed = body.flatMap { s3ParseError(xml: String(decoding: $0, as: UTF8.self)) }
            throw SyncError.s3(status: code, code: parsed?.code, message: parsed?.message)
        }
    }
}

// MARK: - S3 Connection Check

/// 4-step S3 diagnostic reusing `WebDAVCheck` & `WebDAVCheckCard`:
/// 1) endpoint reachable, 2) TLS certificate, 3) SigV4 credentials & bucket list, 4) prefix read/write + cleanup.
enum S3Check {
    static func run(_ account: Sync.S3Account, update: (WebDAVCheck) -> Void) async -> WebDAVCheck {
        var c = WebDAVCheck(steps: [
            .init(id: 0, title: String(localized: "接入点连接")),
            .init(id: 1, title: String(localized: "证书有效")),
            .init(id: 2, title: String(localized: "凭证和存储桶有效")),
            .init(id: 3, title: String(localized: "目录读写权限")),
        ])
        let clock = ContinuousClock()
        let started = clock.now

        func done() -> WebDAVCheck {
            c.finished = Date()
            c.took = clock.now - started
            update(c)
            return c
        }
        func stop(at i: Int, _ title: String, _ note: String, code: Bool = false, _ fix: WebDAVCheck.Fix) -> WebDAVCheck {
            c.steps[i].title = title
            c.steps[i].note = note
            c.steps[i].mark = .bad
            c.steps[i].code = code
            c.fixAfter = i
            c.fix = fix
            for j in (i + 1) ..< c.steps.count {
                c.steps[j].note = i == 0 ? String(localized: "跳过（需先连接服务器）") : i == 2 ? String(localized: "跳过（需先通过校验）") : String(localized: "待检测")
            }
            return done()
        }

        let resolved: S3ResolvedEndpoint
        do {
            resolved = try s3ResolveEndpoint(config: account.coreConfig)
        } catch {
            return stop(at: 0, String(localized: "配置格式有误"), "", .init(
                headline: String(localized: "请检查接入点和存储桶名。"),
                before: String(localized: "接入点需要以 https:// 或 http:// 开头，存储桶名不能包含斜杠或空格。")))
        }

        let scheme = resolved.endpoint.lowercased().hasPrefix("http://") ? "http" : "https"
        guard let probeURL = URL(string: "\(scheme)://\(resolved.host)/") else {
            return stop(at: 0, String(localized: "接入点格式有误"), resolved.host, .init(
                headline: String(localized: "看看接入点地址对不对。"),
                before: String(localized: "例如 https://<账户ID>.r2.cloudflarestorage.com 或 https://oss-cn-hangzhou.aliyuncs.com。")))
        }

        // 1 & 2: reachability + TLS certificate
        c.steps[0].mark = .running
        update(c)
        let peek = TrustPeek()
        var probe = URLRequest(url: probeURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        probe.httpMethod = "HEAD"
        probe.setValue(resolved.userAgent, forHTTPHeaderField: "User-Agent")
        let t0 = clock.now
        do {
            _ = try await URLSession.shared.data(for: probe, delegate: peek)
        } catch let e as URLError where WebDAVCheck.certificateCodes.contains(e.code) {
            c.steps[0].mark = .ok
            c.steps[0].note = "\(WebDAVCheck.ms(clock.now - t0)) ms"
            return stop(at: 1, String(localized: "证书不受信任"),
                        e.code == .serverCertificateHasBadDate ? String(localized: "已经过期")
                            : e.code == .serverCertificateNotYetValid ? String(localized: "还没生效")
                            : String(localized: "自签名或来路不明"),
                        .init(headline: String(localized: "语阅只连证书可信的服务器。"),
                              before: String(localized: "自建 MinIO / RustFS 等服务请配受信任的 HTTPS 证书，或在局域网使用 http:// 地址。")))
        } catch let e as URLError {
            let (title, note): (String, String) = switch e.code {
            case .notConnectedToInternet: (String(localized: "没有联网"), "")
            case .timedOut: (String(localized: "无法连接接入点"), String(localized: "超时"))
            case .cannotFindHost, .dnsLookupFailed: (String(localized: "找不到这个接入点"), resolved.host)
            default: (String(localized: "无法连接接入点"), "")
            }
            return stop(at: 0, title, note, .init(
                headline: e.code == .notConnectedToInternet ? String(localized: "联上网再试。") : String(localized: "看看接入点地址和寻址风格对不对。"),
                before: String(localized: "自建 MinIO、Cloudflare R2 通常用路径风格；阿里云 OSS、腾讯云 COS、AWS S3 通常用虚拟主机风格。")))
        } catch {
            return stop(at: 0, String(localized: "无法连接接入点"), "", .init(
                headline: String(localized: "看看接入点地址对不对。"),
                before: Library.message(for: error)))
        }

        c.steps[0].mark = .ok
        c.steps[0].note = "\(WebDAVCheck.ms(clock.now - t0)) ms"
        if scheme == "http" {
            c.steps[1].title = String(localized: "没有加密")
            c.steps[1].note = String(localized: "http，传输未加密")
            c.steps[1].mark = .warn
        } else {
            c.steps[1].mark = .ok
            c.steps[1].note = peek.expiry.map {
                String(localized: "到 \(Calendar.current.component(.year, from: $0)) 年 \(Calendar.current.component(.month, from: $0)) 月")
            } ?? String(localized: "已验证")
        }
        c.steps[2].mark = .running
        update(c)

        // 3: SigV4 credentials & bucket list
        let folder = S3Folder(account)
        do {
            try await folder.prepare()
        } catch SyncError.s3(let status, let errCode, _) {
            let note = errCode ?? "HTTP \(status)"
            let (title, fix): (String, WebDAVCheck.Fix) = switch errCode {
            case "InvalidAccessKeyId":
                (String(localized: "AccessKey ID 不存在"), .init(
                    headline: String(localized: "再核对一遍 AccessKey ID。"),
                    before: String(localized: "确认复制完整且没有多余空格，并且这组密钥处于启用状态。")))
            case "SignatureDoesNotMatch":
                (String(localized: "签名校验没通过"), .init(
                    headline: String(localized: "检查 AccessKey Secret 和区域（Region）。"),
                    before: String(localized: "当前推断区域为 "), path: resolved.region,
                    after: String(localized: "；如果服务商要求特定区域名，请在下方「区域」栏手动填写。")))
            case "NoSuchBucket":
                (String(localized: "找不到这个存储桶"), .init(
                    headline: String(localized: "核对存储桶名称和所在区域。"),
                    before: String(localized: "请确认存储桶已经创建，且接入点地址对应这个桶所在的地域。")))
            case "RequestTimeTooSkewed":
                (String(localized: "系统时间偏差过大"), .init(
                    headline: String(localized: "S3 V4 签名要求设备时间准确。"),
                    before: String(localized: "请在系统设置里开启自动校准日期与时间后再试。")))
            case "PermanentRedirect", "AuthorizationHeaderMalformed", "IllegalLocationConstraintException":
                (String(localized: "区域或寻址方式不匹配"), .init(
                    headline: String(localized: "请核对「区域」和「寻址风格」。"),
                    before: String(localized: "当前使用区域 "), path: resolved.region,
                    after: resolved.virtualHosted ? String(localized: "（虚拟主机风格），可尝试切换寻址风格或手填区域。") : String(localized: "（路径风格），可尝试切换寻址风格或手填区域。")))
            case "AccessDenied":
                (String(localized: "没有访问这个桶的权限"), .init(
                    headline: String(localized: "密钥缺少列出和读写对象的权限。"),
                    before: String(localized: "请为这组 AccessKey 授予目标存储桶的 ListBucket、GetObject、PutObject、DeleteObject 权限。")))
            default:
                (status == 403 || status == 401 ? String(localized: "凭证或权限不对") : String(localized: "服务器返回错误（\(status)）"), .init(
                    headline: String(localized: "请核对密钥、存储桶名与接入点。"),
                    before: status == 401
                        ? String(localized: "确认服务商支持 AWS Signature V4，且存储桶与接入点所在地域一致；若服务端校验客户端标识，请在下方填写 User-Agent 后重试。")
                        : String(localized: "确认服务商支持 AWS Signature V4，并且存储桶与接入点所在地域一致。")))
            }
            return stop(at: 2, title, note, code: true, fix)
        } catch {
            return stop(at: 2, String(localized: "验证凭证时断了"), Sync.message(for: error), .init(
                headline: String(localized: "网络不稳，再试一次。"), before: ""))
        }

        c.steps[2].mark = .ok
        c.steps[2].note = "\(account.bucket) · \(resolved.region)"
        c.steps[3].mark = .running
        update(c)

        // 4: write + delete a probe object under prefix
        do {
            let probeName = ".yuyue-check-\(UUID().uuidString.prefix(8))"
            try await folder.write(probeName, Data("ok".utf8))
            try? await folder.delete(probeName)
        } catch SyncError.s3(let status, let errCode, _) {
            return stop(at: 3, String(localized: "目录无写入权限"), errCode ?? "HTTP \(status)", code: true, .init(
                headline: String(localized: "这组密钥没有写入权限。"),
                before: String(localized: "请在云存储控制台为该密钥开启 PutObject 与 DeleteObject 权限。")))
        } catch {
            return stop(at: 3, String(localized: "目录无写入权限"), Sync.message(for: error), .init(
                headline: String(localized: "网络不稳，再试一次。"), before: ""))
        }

        c.steps[3].mark = .ok
        c.steps[3].note = resolved.prefix.isEmpty ? "/\(account.bucket)" : "/\(account.bucket)/\(resolved.prefix)"
        return done()
    }
}
