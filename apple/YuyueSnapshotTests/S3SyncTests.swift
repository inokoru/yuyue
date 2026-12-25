#if os(macOS)
import Foundation
import Testing
import YuyueCore
@testable import Yuyue

@MainActor
struct S3SyncTests {
    @Test func `S3 core resolves Cloudflare R2, Aliyun OSS, Tencent COS, and MinIO endpoints`() throws {
        let r2 = try s3ResolveEndpoint(config: Sync.S3Account(
            endpoint: "https://acct123.r2.cloudflarestorage.com/",
            bucket: "yuyue-sync",
            accessKeyID: "AKIA_TEST",
            secretAccessKey: "SECRET_TEST",
            region: "",
            prefix: "/语阅/",
            addressing: .auto
        ).coreConfig)
        #expect(r2.region == "auto")
        #expect(!r2.virtualHosted)
        #expect(r2.prefix == "语阅")

        let oss = try s3ResolveEndpoint(config: Sync.S3Account(
            endpoint: "https://oss-cn-hangzhou.aliyuncs.com",
            bucket: "my-books",
            accessKeyID: "AKIA_TEST",
            secretAccessKey: "SECRET_TEST",
            region: "",
            prefix: "语阅",
            addressing: .auto
        ).coreConfig)
        #expect(oss.region == "cn-hangzhou")
        #expect(oss.virtualHosted)
        #expect(oss.host == "my-books.oss-cn-hangzhou.aliyuncs.com")

        let minio = try s3ResolveEndpoint(config: Sync.S3Account(
            endpoint: "http://192.168.1.10:9000",
            bucket: "yuyue",
            accessKeyID: "minio",
            secretAccessKey: "minio123",
            region: "",
            prefix: "",
            addressing: .auto
        ).coreConfig)
        #expect(minio.region == "us-east-1")
        #expect(!minio.virtualHosted)
        #expect(minio.host == "192.168.1.10:9000")
    }

    @Test func `S3Folder builds SigV4 headers and parses ListObjectsV2 pages`() throws {
        let account = Sync.S3Account(
            endpoint: "https://acct.r2.cloudflarestorage.com",
            bucket: "books",
            accessKeyID: "AKIAIOSFODNN7EXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            region: "",
            prefix: "语阅",
            addressing: .auto
        )
        let folder = S3Folder(account)
        let signed = try s3SignList(config: account.coreConfig, continuationToken: nil, maxKeys: 100, timestampUnixSecs: 1_700_000_000)
        let req = try folder.makeRequest(signed, timeout: 20)
        #expect(req.httpMethod == "GET")
        #expect(req.value(forHTTPHeaderField: "Authorization")?.hasPrefix("AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/") == true)
        #expect(req.value(forHTTPHeaderField: "x-amz-date") != nil)
        #expect(req.value(forHTTPHeaderField: "x-amz-content-sha256") != nil)
        #expect(req.value(forHTTPHeaderField: "User-Agent") == "Yuyue/1.0")

        var customAccount = account
        customAccount.userAgent = "MyClient/1.0"
        let customSigned = try s3SignList(config: customAccount.coreConfig, continuationToken: nil, maxKeys: 100, timestampUnixSecs: 1_700_000_000)
        let customReq = try S3Folder(customAccount).makeRequest(customSigned, timeout: 20)
        #expect(customReq.value(forHTTPHeaderField: "User-Agent") == "MyClient/1.0")
        #expect(customReq.value(forHTTPHeaderField: "Authorization") == req.value(forHTTPHeaderField: "Authorization"))

        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
          <IsTruncated>true</IsTruncated>
          <NextContinuationToken>tok-2</NextContinuationToken>
          <Contents>
            <Key>语阅/dev1.yuyue-sync.json</Key>
            <LastModified>2026-12-01T00:00:00.000Z</LastModified>
            <ETag>"abc123"</ETag>
            <Size>99</Size>
          </Contents>
        </ListBucketResult>
        """
        let page = try s3ParseList(xml: xml, prefix: "语阅")
        #expect(page.nextContinuationToken == "tok-2")
        #expect(page.items.count == 1)
        #expect(page.items[0].name == "dev1.yuyue-sync.json")
        #expect(page.items[0].tag == "abc123|2026-12-01T00:00:00.000Z|99")
    }

    @Test func `S3 error messages map SigV4 codes clearly`() {
        #expect(Sync.message(for: SyncError.s3(status: 403, code: "SignatureDoesNotMatch", message: nil)) == String(localized: "AccessKey 不正确或签名不匹配"))
        #expect(Sync.message(for: SyncError.s3(status: 404, code: "NoSuchBucket", message: nil)) == String(localized: "找不到这个存储桶"))
        #expect(Sync.message(for: SyncError.s3(status: 403, code: "RequestTimeTooSkewed", message: nil)) == String(localized: "设备时间偏差过大，请校准系统时间"))
        #expect(Sync.s3Addressing(from: Sync.s3AddressingKey(.path)) == .path)
        #expect(Sync.s3Addressing(from: Sync.s3AddressingKey(.virtualHosted)) == .virtualHosted)
        #expect(Sync.s3Addressing(from: Sync.s3AddressingKey(.auto)) == .auto)

        let defaultDav = Sync.WebDAVAccount(url: URL(string: "https://dav.example.com/")!, user: "u", password: "p")
        let defaultS3 = Sync.S3Account(endpoint: "https://s3.example.com", bucket: "b", accessKeyID: "k", secretAccessKey: "s")
        #expect(defaultDav.folder == "yuyue")
        #expect(defaultS3.prefix == "yuyue")
    }

    @Test func `Sync foreground cooldown and keepUp interval are conservative`() {
        #expect(Sync.foregroundMinInterval == 2 * 60)
        #expect(Sync.keepUpInterval == .seconds(30 * 60))
        #expect(Sync.exitFlushTimeout == .seconds(3))

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(Sync.shouldRunForegroundSync(now: now, lastSynced: nil, dirty: false))
        #expect(!Sync.shouldRunForegroundSync(now: now, lastSynced: now.addingTimeInterval(-60), dirty: false))
        #expect(Sync.shouldRunForegroundSync(now: now, lastSynced: now.addingTimeInterval(-60), dirty: true))
        #expect(Sync.shouldRunForegroundSync(now: now, lastSynced: now.addingTimeInterval(-120), dirty: false))
    }

    @Test func `PinnedTLS normalizes fingerprints, host-ports, and sanitizes HTML error bodies`() throws {
        let raw = "AB:CD:" + String(repeating: "01", count: 30)
        let norm = try #require(PinnedTLS.normalizeSha256(raw))
        #expect(norm.count == 64)
        #expect(norm == "abcd" + String(repeating: "01", count: 30))
        #expect(PinnedTLS.formatFingerprint(norm).hasPrefix("AB:CD:01:01"))
        #expect(PinnedTLS.normalizeSha256("not-a-hash") == nil)

        #expect(PinnedTLS.canonicalHostPort(URL(string: "https://NAS.Local/dav/")!) == "nas.local:443")
        #expect(PinnedTLS.canonicalHostPort(URL(string: "https://192.168.1.5:5006/dav/")!) == "192.168.1.5:5006")
        #expect(PinnedTLS.extractHost("nas.local:5006") == "nas.local")

        #expect(PinnedTLS.extractServerDetail(Data("<html><body>405</body></html>".utf8), response: nil) == nil)
        #expect(PinnedTLS.extractServerDetail(Data("  Method\n Not Allowed ".utf8), response: nil) == "Method Not Allowed")

        let propMsg = Sync.message(for: SyncError.webdavStatus(405, method: .propfind, detail: nil))
        #expect(propMsg.contains("/dav/"))
        let putMsg = Sync.message(for: SyncError.webdavStatus(405, method: .put, detail: nil))
        #expect(putMsg == String(localized: "服务器拒绝写入（HTTP 405），检查目录路径与 WebDAV 写入权限"))
        let atsMsg = Sync.message(for: URLError(.appTransportSecurityRequiresSecureConnection))
        #expect(atsMsg.contains("http://"))
        let certMsg = Sync.message(for: URLError(.serverCertificateUntrusted))
        #expect(certMsg == String(localized: "服务器证书不受信任，请点击「立即检查」核对证书指纹"))

        let withPin = RemoteSource(
            name: "NAS",
            kind: .webdav,
            url: URL(string: "https://nas.local:5006/dav/")!,
            user: "alice",
            trustedCertSha256: norm,
            trustedCertHost: "nas.local:5006"
        )
        let encoded = try JSONEncoder().encode(withPin)
        let decoded = try JSONDecoder().decode(RemoteSource.self, from: encoded)
        #expect(decoded.pinnedCert?.sha256 == norm)
        #expect(decoded.pinnedCert?.hostPort == "nas.local:5006")
    }

    @Test func `WebDAVCheck supports http and disambiguates OpenList 405 errors`() async throws {
        // 1. Plain http:// WebDAV passes all 4 steps with step 1 warned.
        let okServer = try await LoopbackHTTPServer.start { req in
            switch req.method {
            case "OPTIONS": return .init(status: 200, statusText: "OK", headers: [:], body: Data())
            case "PROPFIND": return .init(status: 207, statusText: "Multi-Status", headers: ["Content-Type": "application/xml"], body: Data("<d:multistatus xmlns:d=\"DAV:\"/>".utf8))
            case "MKCOL", "PUT": return .init(status: 201, statusText: "Created", headers: [:], body: Data())
            case "DELETE": return .init(status: 204, statusText: "No Content", headers: [:], body: Data())
            default: return .init(status: 405, statusText: "Method Not Allowed", headers: [:], body: Data())
            }
        }
        defer { okServer.stop() }
        let okCheck = await WebDAVCheck.run(
            Sync.WebDAVAccount(url: URL(string: "http://127.0.0.1:\(okServer.port)/dav/baidu/")!, user: "alice", password: "pw", folder: "yuyue")
        ) { _ in }
        #expect(okCheck.passed)
        #expect(okCheck.steps[1].mark == .warn)

        // 2. Missing /dav path (PROPFIND 405) stops at Step 2.
        let noDavServer = try await LoopbackHTTPServer.start { req in
            if req.method == "OPTIONS" {
                return .init(status: 200, statusText: "OK", headers: [:], body: Data())
            }
            return .init(status: 405, statusText: "Method Not Allowed", headers: ["Content-Type": "text/plain"], body: Data("Method Not Allowed".utf8))
        }
        defer { noDavServer.stop() }
        let noDavCheck = await WebDAVCheck.run(
            Sync.WebDAVAccount(url: URL(string: "http://127.0.0.1:\(noDavServer.port)/")!, user: "admin", password: "pw", folder: "yuyue")
        ) { _ in }
        #expect(!noDavCheck.passed)
        #expect(noDavCheck.fixAfter == 2)
        #expect(noDavCheck.steps[2].note == "PROPFIND 405")
        #expect(noDavCheck.fix?.serverDetail == "Method Not Allowed")

        // 3. OpenList virtual root /dav/ (MKCOL 405 + PROPFIND /dav/yuyue/ -> 404) stops at Step 3 MKCOL 405.
        let virtualRootServer = try await LoopbackHTTPServer.start { req in
            if req.method == "OPTIONS" {
                return .init(status: 200, statusText: "OK", headers: [:], body: Data())
            }
            if req.method == "PROPFIND", req.path == "/dav/" {
                return .init(status: 207, statusText: "Multi-Status", headers: ["Content-Type": "application/xml"], body: Data("<d:multistatus xmlns:d=\"DAV:\"/>".utf8))
            }
            if req.method == "MKCOL", req.path == "/dav/yuyue/" {
                return .init(status: 405, statusText: "Method Not Allowed", headers: ["Content-Type": "text/plain"], body: Data("storage not found".utf8))
            }
            if req.method == "PROPFIND", req.path == "/dav/yuyue/" {
                return .init(status: 404, statusText: "Not Found", headers: ["Content-Type": "text/plain"], body: Data("object not found".utf8))
            }
            return .init(status: 500, statusText: "Error", headers: [:], body: Data())
        }
        defer { virtualRootServer.stop() }
        let virtualCheck = await WebDAVCheck.run(
            Sync.WebDAVAccount(url: URL(string: "http://127.0.0.1:\(virtualRootServer.port)/dav/")!, user: "admin", password: "pw", folder: "yuyue")
        ) { _ in }
        #expect(!virtualCheck.passed)
        #expect(virtualCheck.fixAfter == 3)
        #expect(virtualCheck.steps[3].note == "MKCOL 405")
        #expect(virtualCheck.fix?.serverDetail == "storage not found")

        // 4. Existing folder (MKCOL 405 + PROPFIND 207) blocked on PUT 405 stops at Step 3 PUT 405.
        let put405Server = try await LoopbackHTTPServer.start { req in
            if req.method == "OPTIONS" {
                return .init(status: 200, statusText: "OK", headers: [:], body: Data())
            }
            if req.method == "PROPFIND" {
                return .init(status: 207, statusText: "Multi-Status", headers: ["Content-Type": "application/xml"], body: Data("<d:multistatus xmlns:d=\"DAV:\"/>".utf8))
            }
            if req.method == "MKCOL" {
                return .init(status: 405, statusText: "Method Not Allowed", headers: [:], body: Data())
            }
            if req.method == "PUT" {
                return .init(status: 405, statusText: "Method Not Allowed", headers: ["Content-Type": "text/plain"], body: Data("write denied".utf8))
            }
            return .init(status: 500, statusText: "Error", headers: [:], body: Data())
        }
        defer { put405Server.stop() }
        let putCheck = await WebDAVCheck.run(
            Sync.WebDAVAccount(url: URL(string: "http://127.0.0.1:\(put405Server.port)/dav/baidu/")!, user: "admin", password: "pw", folder: "yuyue")
        ) { _ in }
        #expect(!putCheck.passed)
        #expect(putCheck.fixAfter == 3)
        #expect(putCheck.steps[3].note == "PUT 405")
        #expect(putCheck.fix?.serverDetail == "write denied")
    }
}
#endif
