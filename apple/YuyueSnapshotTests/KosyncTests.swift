import Foundation
import Testing
import YuyueCore
@testable import Yuyue

struct KosyncTests {
    @Test func `builds KOSync request headers and normalizes server URL`() throws {
        let normalized = try kosyncNormalizeServerUrl(raw: "https://books.example.com/api/v1/koreader/syncs/progress/")
        #expect(normalized == "https://books.example.com/api/v1/koreader")

        let cfg = KosyncConfig(
            serverUrl: normalized,
            username: "reader",
            password: "secret",
            deviceName: "Mac",
            matchMode: .binary
        )
        let auth = try kosyncBuildAuthRequest(config: cfg)
        let urlReq = try KosyncSync.makeURLRequest(auth, timeout: 15)
        #expect(urlReq.httpMethod == "GET")
        #expect(urlReq.url?.absoluteString == "https://books.example.com/api/v1/koreader/users/auth")
        #expect(urlReq.value(forHTTPHeaderField: "Accept") == "application/vnd.koreader.v1+json")
        #expect(urlReq.value(forHTTPHeaderField: "x-auth-user") == "reader")
        #expect(urlReq.value(forHTTPHeaderField: "x-auth-key") == "5ebe2294ecd0e0f08eab7690d2a6ee69")
    }

    @Test func `infers BookOrbit and Komga KOSync URLs from OPDS sources`() {
        let bookorbit = RemoteSource(
            name: "BookOrbit",
            kind: .opds,
            url: URL(string: "https://orbit.example.com/api/v1/opds")!
        )
        let suggested = KosyncSync.suggestServer(from: [bookorbit])
        #expect(suggested?.sourceName == "BookOrbit")
        #expect(suggested?.serverURL == "https://orbit.example.com/api/v1/koreader")

        let komga = RemoteSource(
            name: "Komga",
            kind: .opds,
            url: URL(string: "http://192.168.1.8:25600/opds/v1.2/catalog")!
        )
        let komgaSuggested = KosyncSync.suggestServer(from: [komga])
        #expect(komgaSuggested?.serverURL == "http://192.168.1.8:25600/koreader")
    }

    @Test func `classifies KOSync HTTP errors strictly by status code`() {
        #expect(kosyncClassifyHttpError(status: 401, body: "") == .unauthorized)
        #expect(kosyncClassifyHttpError(status: 403, body: "") == .forbidden)
        #expect(kosyncClassifyHttpError(status: 404, body: "") == .notFound)
        #expect(kosyncClassifyHttpError(status: 412, body: "") == .preconditionFailed)
        #expect(kosyncClassifyHttpError(status: 429, body: "") == .rateLimited)
        #expect(kosyncClassifyHttpError(status: 503, body: "") == .serverError)
    }

    @Test func `roundtrips progress hash push and pull through YuyueCore`() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "yuyue-kosync-swift-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let txt = tmp.appending(path: "sample.txt")
        let content = (1 ... 40).map { "第\($0)段测试阅读内容，用于验证 KOReader 进度同步的往返映射。" }.joined(separator: "\n\n")
        try content.write(to: txt, atomically: true, encoding: .utf8)

        let coreA = try YuyueCore.open(dataDir: tmp.appending(path: "libA").path(percentEncoded: false), deviceName: "Mac", platform: "macos")
        let book = try coreA.importBook(path: txt.path(percentEncoded: false))
        try coreA.saveProgress(bookId: book.id, position: Position(section: 0, sentence: 20))

        let payload = try #require(try coreA.kosyncPreparePush(bookId: book.id, mode: .binary, deviceName: "Mac", force: false))
        #expect(payload.document.count == 32)
        #expect(payload.percentage > 0.3)

        let coreB = try YuyueCore.open(dataDir: tmp.appending(path: "libB").path(percentEncoded: false), deviceName: "iPhone", platform: "ios")
        let bookB = try coreB.importBook(path: txt.path(percentEncoded: false))
        let remote = KosyncRemoteProgress(
            document: payload.document,
            percentage: payload.percentage,
            progress: payload.progress,
            device: "BookOrbit",
            deviceId: "bookorbit-web",
            timestamp: Int64(Date().timeIntervalSince1970) + 120
        )
        let outcome = try coreB.kosyncApplyPull(bookId: bookB.id, remote: remote)
        #expect(outcome.status == .applied)

        let latest = try #require(try coreB.latestProgress(bookId: bookB.id))
        #expect(!latest.thisDevice)
        #expect(latest.deviceName == "BookOrbit")
        #expect(latest.position.sentence >= 15)
    }
}
