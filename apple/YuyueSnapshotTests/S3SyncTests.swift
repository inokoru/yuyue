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
        customAccount.userAgent = "S3Drive/1.0"
        let customSigned = try s3SignList(config: customAccount.coreConfig, continuationToken: nil, maxKeys: 100, timestampUnixSecs: 1_700_000_000)
        let customReq = try S3Folder(customAccount).makeRequest(customSigned, timeout: 20)
        #expect(customReq.value(forHTTPHeaderField: "User-Agent") == "S3Drive/1.0")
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
}
#endif
