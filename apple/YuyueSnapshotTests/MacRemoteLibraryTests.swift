#if os(macOS)
import AppKit
import Foundation
import Network
import SwiftUI
import Testing
@testable import Yuyue

struct MacRemoteLibraryTests {
    @Test(arguments: [
        "opds",
        "calibre",
        "kavita",
        "komga",
        "远程书库",
        "书库来源",
        "ycsk",
    ])
    @MainActor
    func `settings search finds remote library sources`(query: String) {
        let items = SettingsSearchIndex.allItems(liquidGlassSupported: true)
        let hits = SettingsSearchIndex.search(query, in: items)
        #expect(hits.contains { $0.item.anchor == .generalRemoteSources })
    }

    @Test func `OPDS client fetches root navigation, subfolder, search, auth, and downloads book`() async throws {
        let expectedAuth = "Basic " + Data("reader:secret".utf8).base64EncodedString()
        let bookPayload = Data("PK\u{03}\u{04}dummy-epub-bytes".utf8)

        let server = try await LoopbackHTTPServer.start { req in
            if req.headers["authorization"] != expectedAuth {
                return .init(
                    status: 401,
                    statusText: "Unauthorized",
                    headers: ["WWW-Authenticate": "Basic realm=\"YuyueTest\""],
                    body: Data()
                )
            }
            switch req.path {
            case "/opds":
                let xml = """
                <?xml version="1.0" encoding="UTF-8"?>
                <feed xmlns="http://www.w3.org/2005/Atom">
                  <title>Test Calibre</title>
                  <link rel="search" type="application/atom+xml" href="/opds/search?q={searchTerms}"/>
                  <entry>
                    <id>cat-new</id>
                    <title>最新</title>
                    <link rel="subsection" type="application/atom+xml;profile=opds-catalog" href="/opds/new"/>
                  </entry>
                  <entry>
                    <id>cat-authors</id>
                    <title>作者</title>
                    <link rel="subsection" type="application/atom+xml;profile=opds-catalog" href="/opds/authors"/>
                  </entry>
                </feed>
                """
                return .ok(contentType: "application/atom+xml; charset=utf-8", body: Data(xml.utf8))

            case "/opds/new":
                let xml = """
                <?xml version="1.0" encoding="UTF-8"?>
                <feed xmlns="http://www.w3.org/2005/Atom">
                  <title>最新</title>
                  <entry>
                    <id>urn:book:beiying</id>
                    <title>背影</title>
                    <author><name>朱自清</name></author>
                    <link rel="http://opds-spec.org/acquisition" type="application/epub+zip" href="/books/beiying.epub" length="\(bookPayload.count)"/>
                  </entry>
                </feed>
                """
                return .ok(contentType: "application/atom+xml; charset=utf-8", body: Data(xml.utf8))

            case let p where p.hasPrefix("/opds/search?q="):
                let xml = """
                <?xml version="1.0" encoding="UTF-8"?>
                <feed xmlns="http://www.w3.org/2005/Atom">
                  <title>搜索结果</title>
                  <entry>
                    <id>urn:book:gatsby</id>
                    <title>The Great Gatsby</title>
                    <author><name>F. Scott Fitzgerald</name></author>
                    <link rel="http://opds-spec.org/acquisition" type="application/epub+zip" href="/books/gatsby.epub" length="\(bookPayload.count)"/>
                  </entry>
                </feed>
                """
                return .ok(contentType: "application/atom+xml; charset=utf-8", body: Data(xml.utf8))

            case "/books/beiying.epub":
                return .ok(contentType: "application/epub+zip", body: bookPayload)

            default:
                return .init(status: 404, statusText: "Not Found", headers: [:], body: Data())
            }
        }
        defer { server.stop() }

        let baseURL = try #require(URL(string: "http://127.0.0.1:\(server.port)/opds"))
        let source = RemoteSource(name: "Test Calibre", kind: .opds, url: baseURL, user: "reader")

        // Wrong password must fail with RemoteError.login.
        do {
            _ = try await RemoteClient(source, password: "wrong").feed()
            Issue.record("Expected RemoteError.login for wrong credentials")
        } catch let error as RemoteError {
            if case .login = error {
                // expected
            } else {
                Issue.record("Expected .login, got \(error)")
            }
        }

        // Valid credentials load root categories and search template.
        let client = RemoteClient(source, password: "secret")
        let root = try await client.feed()
        #expect(root.entries.count == 2)
        #expect(root.entries.allSatisfy { !$0.isBook })
        let searchTemplate = try #require(root.search)
        let searchURL = try #require(client.search(searchTemplate, "Gatsby"))

        // Open first category and download book.
        guard case .folder(let firstURL) = root.entries[0].kind else {
            Issue.record("Expected first root entry to be a folder")
            return
        }
        let page = try await client.feed(firstURL)
        #expect(page.entries.count == 1)
        let book = page.entries[0]
        #expect(book.title == "背影")
        #expect(book.author == "朱自清")
        #expect(book.format == "EPUB")

        let downloaded = try await client.download(book) { _ in }
        defer { try? FileManager.default.removeItem(at: downloaded.deletingLastPathComponent()) }
        #expect(downloaded.lastPathComponent == "beiying.epub")
        #expect(try Data(contentsOf: downloaded) == bookPayload)

        // OpenSearch returns matching results.
        let found = try await client.feed(searchURL)
        #expect(found.entries.first?.title == "The Great Gatsby")
    }

    @Test func `WebDAV client parses PROPFIND listing with UTF-8 paths and downloads file`() async throws {
        let expectedAuth = "Basic " + Data("alice:pass123".utf8).base64EncodedString()
        let txtPayload = Data("背影正文内容".utf8)

        let server = try await LoopbackHTTPServer.start { req in
            if req.headers["authorization"] != expectedAuth {
                return .init(
                    status: 401,
                    statusText: "Unauthorized",
                    headers: ["WWW-Authenticate": "Basic realm=\"YuyueDAV\""],
                    body: Data()
                )
            }
            if req.method == "PROPFIND", req.path == "/dav/books/" {
                let xml = """
                <?xml version="1.0" encoding="utf-8"?>
                <d:multistatus xmlns:d="DAV:">
                  <d:response>
                    <d:href>/dav/books/</d:href>
                    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
                  </d:response>
                  <d:response>
                    <d:href>/dav/books/%E5%B0%8F%E8%AF%B4/</d:href>
                    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype><d:displayname>小说</d:displayname></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
                  </d:response>
                  <d:response>
                    <d:href>/dav/books/%E8%83%8C%E5%BD%B1.txt</d:href>
                    <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>\(txtPayload.count)</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
                  </d:response>
                  <d:response>
                    <d:href>/dav/books/.DS_Store</d:href>
                    <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>100</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
                  </d:response>
                  <d:response>
                    <d:href>/dav/books/archive.zip</d:href>
                    <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>50</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
                  </d:response>
                </d:multistatus>
                """
                return .init(status: 207, statusText: "Multi-Status", headers: ["Content-Type": "application/xml; charset=utf-8"], body: Data(xml.utf8))
            }
            if req.method == "GET", req.path == "/dav/books/%E8%83%8C%E5%BD%B1.txt" {
                return .ok(contentType: "text/plain; charset=utf-8", body: txtPayload)
            }
            return .init(status: 404, statusText: "Not Found", headers: [:], body: Data())
        }
        defer { server.stop() }

        let baseURL = try #require(URL(string: "http://127.0.0.1:\(server.port)/dav/books/"))
        let source = RemoteSource(name: "Local DAV", kind: .webdav, url: baseURL, user: "alice")
        let client = RemoteClient(source, password: "pass123")

        let feed = try await client.feed()
        // Dotfiles and unsupported .zip files are filtered out; folders come first.
        #expect(feed.entries.count == 2)
        #expect(feed.entries[0].title == "小说")
        #expect(!feed.entries[0].isBook)
        #expect(feed.entries[1].title == "背影")
        #expect(feed.entries[1].isBook)
        #expect(feed.entries[1].format == "TXT")

        let file = try await client.download(feed.entries[1]) { _ in }
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        #expect(file.lastPathComponent == "背影.txt")
        #expect(try Data(contentsOf: file) == txtPayload)
    }

    @Test @MainActor func `shelf filter round-trips remote source ids and falls back when removed`() {
        #expect(ShelfFilter.remote("src-1").storageKey == "remote:src-1")
        #expect(ShelfFilter.parse("remote:src-1") == .remote("src-1"))
        #expect(ShelfFilter.parse("remote:") == .all)
        #expect(ShelfFilter.resolveValid(.remote("src-1"), collectionIDs: [], sourceIDs: ["src-1"]) == .remote("src-1"))
        #expect(ShelfFilter.resolveValid(.remote("gone"), collectionIDs: [], sourceIDs: ["src-1"]) == .all)
    }

    @Test @MainActor func `macOS remote library canvas, popover, and source sheet render cleanly in light and dark modes`() throws {
        let library = try Library()
        let previewDir = ProcessInfo.processInfo.environment["YY_REMOTE_PREVIEW_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
        if let previewDir {
            try FileManager.default.createDirectory(at: previewDir, withIntermediateDirectories: true)
        }
        let sampleSource = RemoteSource(name: "家里的 Calibre", kind: .opds, url: URL(string: "http://127.0.0.1:8780/opds")!)
        let sampleChips: [RemoteEntry] = [
            RemoteEntry(id: "c1", title: "全部书目", kind: .folder(URL(string: "http://127.0.0.1:8780/opds/cat/all")!)),
            RemoteEntry(id: "c2", title: "中文书", kind: .folder(URL(string: "http://127.0.0.1:8780/opds/cat/zh")!)),
            RemoteEntry(id: "c3", title: "英文原著", kind: .folder(URL(string: "http://127.0.0.1:8780/opds/cat/en")!)),
            RemoteEntry(id: "c4", title: "PDF 与 TXT", kind: .folder(URL(string: "http://127.0.0.1:8780/opds/cat/other")!)),
        ]
        let sampleFeed = RemoteFeed(
            title: "全部书目",
            entries: [
                RemoteEntry(id: "b1", title: "红楼梦", author: "曹雪芹", kind: .book(URL(string: "http://127.0.0.1:8780/opds/file/hongloumeng.epub")!, type: "application/epub+zip"), size: 1_560_000, format: "EPUB"),
                RemoteEntry(id: "b2", title: "背影", author: "朱自清", kind: .book(URL(string: "http://127.0.0.1:8780/opds/file/beiying.epub")!, type: "application/epub+zip"), size: 86_000, format: "EPUB"),
                RemoteEntry(id: "b3", title: "The Great Gatsby", author: "F. Scott Fitzgerald", kind: .book(URL(string: "http://127.0.0.1:8780/opds/file/great-gatsby.epub")!, type: "application/epub+zip"), size: 320_000, format: "EPUB"),
                RemoteEntry(id: "b4", title: "Pride and Prejudice", author: "Jane Austen", kind: .book(URL(string: "http://127.0.0.1:8780/opds/file/pride-and-prejudice.epub")!, type: "application/epub+zip"), size: 480_000, format: "EPUB"),
                RemoteEntry(id: "b5", title: "乡土中国", author: "费孝通", kind: .book(URL(string: "http://127.0.0.1:8780/opds/file/xiangtu.epub")!, type: "application/epub+zip"), size: 240_000, format: "EPUB"),
                RemoteEntry(id: "b6", title: "示例 PDF 文档", author: "语阅测试", kind: .book(URL(string: "http://127.0.0.1:8780/opds/file/sample.pdf")!, type: "application/pdf"), size: 128_000, format: "PDF"),
            ],
            search: "http://127.0.0.1:8780/opds/search?q={searchTerms}"
        )
        let views: [(String, Bool, NSSize, AnyView)] = [
            ("canvas-grid-light", false, NSSize(width: 820, height: 560), AnyView(
                MacRemoteCanvasView(library: library, source: sampleSource, initialFeed: sampleFeed, initialChips: sampleChips)
            )),
            ("canvas-grid-dark", true, NSSize(width: 820, height: 560), AnyView(
                MacRemoteCanvasView(library: library, source: sampleSource, initialFeed: sampleFeed, initialChips: sampleChips)
            )),
            ("popover-light", false, NSSize(width: 364, height: 240), AnyView(
                ZStack {
                    YYColor.bg
                    MacImportPopover(library: library, tint: .byDefault, onImportLocal: {}, onOpenSource: { _ in }, onAddSource: {})
                }
            )),
            ("popover-dark", true, NSSize(width: 364, height: 240), AnyView(
                ZStack {
                    YYColor.bg
                    MacImportPopover(library: library, tint: .byDefault, onImportLocal: {}, onOpenSource: { _ in }, onAddSource: {})
                }
            )),
            ("form-opds-light", false, NSSize(width: 496, height: 428), AnyView(
                MacRemoteSourceSheet(library: library, source: nil, initialKind: .opds)
            )),
            ("form-checking-light", false, NSSize(width: 496, height: 428), AnyView(
                MacRemoteSourceSheet(library: library, source: sampleSource, initialChecking: true)
            )),
            ("form-error-light", false, NSSize(width: 496, height: 428), AnyView(
                MacRemoteSourceSheet(
                    library: library,
                    source: sampleSource,
                    initialProblem: "连不上 12313：看看地址对不对，这台 Mac 和书库是不是在同一个网络"
                )
            )),
            ("form-opds-dark", true, NSSize(width: 496, height: 428), AnyView(
                MacRemoteSourceSheet(library: library, source: sampleSource)
            )),
        ]
        for (name, dark, size, view) in views {
            let framed = view
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, dark ? .dark : .light)
                .transaction { $0.disablesAnimations = true }
            let hosting = NSHostingView(rootView: framed)
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()
            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            #expect(png.count > 1000)
            if let previewDir {
                try png.write(to: previewDir.appending(path: "\(name).png"))
            }
        }
    }
}

// MARK: - Minimal Loopback HTTP Test Server

final class LoopbackHTTPServer: @unchecked Sendable {
    struct Request: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
    }

    struct Response: Sendable {
        let status: Int
        let statusText: String
        let headers: [String: String]
        let body: Data

        static func ok(contentType: String, body: Data) -> Response {
            Response(status: 200, statusText: "OK", headers: ["Content-Type": contentType], body: body)
        }
    }

    let port: UInt16
    private let listener: NWListener
    private let queue: DispatchQueue

    private init(port: UInt16, listener: NWListener, queue: DispatchQueue) {
        self.port = port
        self.listener = listener
        self.queue = queue
    }

    static func start(handler: @escaping @Sendable (Request) -> Response) async throws -> LoopbackHTTPServer {
        let queue = DispatchQueue(label: "yuyue.test.loopback-http")
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { conn in
            conn.start(queue: queue)
            Self.readRequest(on: conn, buffer: Data(), handler: handler)
        }

        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            let once = OnceContinuation(cont)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let p = listener.port?.rawValue {
                        once.resume(returning: p)
                    }
                case .failed(let err):
                    once.resume(throwing: err)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        return LoopbackHTTPServer(port: port, listener: listener, queue: queue)
    }

    func stop() {
        listener.cancel()
    }

    private final class OnceContinuation: @unchecked Sendable {
        private let lock = NSLock()
        private var cont: CheckedContinuation<UInt16, any Error>?

        init(_ cont: CheckedContinuation<UInt16, any Error>) {
            self.cont = cont
        }

        func resume(returning value: UInt16) {
            let c = lock.withLock { defer { cont = nil }; return cont }
            c?.resume(returning: value)
        }

        func resume(throwing error: any Error) {
            let c = lock.withLock { defer { cont = nil }; return cont }
            c?.resume(throwing: error)
        }
    }

    private static func readRequest(on conn: NWConnection, buffer: Data, handler: @escaping @Sendable (Request) -> Response) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            var next = buffer
            if let data { next.append(data) }
            let sep = Data("\r\n\r\n".utf8)
            if let range = next.range(of: sep) {
                let head = String(decoding: next[..<range.lowerBound], as: UTF8.self)
                let lines = head.components(separatedBy: "\r\n")
                let first = (lines.first ?? "").split(separator: " ")
                let method = first.first.map(String.init) ?? "GET"
                let path = first.count > 1 ? String(first[1]) : "/"
                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    if let idx = line.firstIndex(of: ":") {
                        let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                        let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                        headers[k] = v
                    }
                }
                let contentLen = headers["content-length"].flatMap(Int.init) ?? 0
                let bodyHave = next.count - range.upperBound
                if bodyHave < contentLen && !isComplete && error == nil {
                    readRequest(on: conn, buffer: next, handler: handler)
                    return
                }
                let resp = handler(Request(method: method, path: path, headers: headers))
                var raw = "HTTP/1.1 \(resp.status) \(resp.statusText)\r\n"
                for (k, v) in resp.headers {
                    raw += "\(k): \(v)\r\n"
                }
                raw += "Content-Length: \(resp.body.count)\r\nConnection: close\r\n\r\n"
                var payload = Data(raw.utf8)
                payload.append(resp.body)
                conn.send(content: payload, completion: .contentProcessed { _ in
                    conn.cancel()
                })
                return
            }
            if isComplete || error != nil {
                conn.cancel()
                return
            }
            readRequest(on: conn, buffer: next, handler: handler)
        }
    }
}
#endif
