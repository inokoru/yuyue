#if os(macOS)
import Foundation
import Testing
import YuyueCore
@testable import Yuyue

@MainActor
struct SyncCellularTests {
    private actor FakeSyncFolder: SyncFolder {
        let files: [String: Data]
        private(set) var downloadedNames: [String] = []

        init(files: [String: Data]) {
            self.files = files
        }

        func prepare() async throws {}

        func list() async throws -> [String: String] {
            files.mapValues { "tag-\($0.count)" }
        }

        func read(_ name: String) async throws -> Data {
            guard let data = files[name] else { throw SyncError.status(404) }
            return data
        }

        func write(_ name: String, _ data: Data) async throws {}

        func upload(_ name: String, from file: URL) async throws {}

        func download(_ name: String, to file: URL) async throws {
            downloadedNames.append(name)
            guard let data = files[name] else { throw SyncError.status(404) }
            try data.write(to: file)
        }
    }

    private func unavailableBook(id: String, title: String, format: BookFormat = .epub) -> BookSummary {
        BookSummary(
            id: id,
            title: title,
            authors: ["Author"],
            language: "zh",
            format: format,
            coverPath: nil,
            addedAt: 1,
            openedAt: nil,
            finishedAt: nil,
            progress: 0.25,
            status: .reading,
            collections: [],
            readMinutes: 60,
            listenMinutes: 0,
            available: false,
            page: 0,
            record: false,
            rating: nil,
            comment: nil,
            tags: [],
            startedAt: nil,
            manual: nil
        )
    }

    @Test func `cellular book-file sync gating keeps audiobook recordings Wi-Fi-only`() {
        #expect(!Sync.shouldSyncBookFiles(syncsFiles: false, allowCellular: false, onWifi: true))
        #expect(!Sync.shouldSyncBookFiles(syncsFiles: false, allowCellular: true, onWifi: true))
        #expect(!Sync.shouldSyncBookFiles(syncsFiles: false, allowCellular: true, onWifi: false))

        #expect(Sync.shouldSyncBookFiles(syncsFiles: true, allowCellular: false, onWifi: true))
        #expect(!Sync.shouldSyncBookFiles(syncsFiles: true, allowCellular: false, onWifi: false))
        #expect(Sync.shouldSyncBookFiles(syncsFiles: true, allowCellular: true, onWifi: true))
        #expect(Sync.shouldSyncBookFiles(syncsFiles: true, allowCellular: true, onWifi: false))

        #expect(Sync.shouldSyncRecordings(syncsRecordings: true, onWifi: true))
        #expect(!Sync.shouldSyncRecordings(syncsRecordings: true, onWifi: false))
        #expect(!Sync.shouldSyncRecordings(syncsRecordings: false, onWifi: true))

        #expect(Sync.shouldConfirmCellularDownload(allowCellular: false, onCellular: true))
        #expect(!Sync.shouldConfirmCellularDownload(allowCellular: true, onCellular: true))
        #expect(!Sync.shouldConfirmCellularDownload(allowCellular: false, onCellular: false))
        #expect(!Sync.shouldConfirmCellularDownload(allowCellular: true, onCellular: false))
    }

    @Test func `remote and local book file resolution matches EPUB and Markdown conventions`() {
        let remoteNames: Set<String> = ["abc.book.epub", "md1.book.txt", "md1.mdbook.md", "md2.book.txt"]

        #expect(Sync.remoteBookFileName(bookID: "abc", isMarkdown: false, in: remoteNames) == "abc.book.epub")
        #expect(Sync.remoteBookFileName(bookID: "md1", isMarkdown: true, in: remoteNames) == "md1.mdbook.md")
        #expect(Sync.remoteBookFileName(bookID: "md2", isMarkdown: true, in: remoteNames) == "md2.book.txt")
        #expect(Sync.remoteBookFileName(bookID: "missing", isMarkdown: false, in: remoteNames) == nil)

        #expect(Sync.localBookFileName(title: "三体/地球往事", remoteName: "abc.book.epub", isMarkdown: false) == "三体 地球往事.epub")
        #expect(Sync.localBookFileName(title: "笔记", remoteName: "md2.book.txt", isMarkdown: true) == "笔记.md")
        #expect(Sync.localBookFileName(title: "...", remoteName: "abc.book.epub", isMarkdown: false) == "book.epub")
    }

    @Test func `on-demand single-book download fetches from SyncFolder and reports missing files`() async throws {
        let folder = FakeSyncFolder(files: [
            "b1.book.epub": Data("epub-bytes".utf8),
            "m1.mdbook.md": Data("# Hello".utf8),
        ])

        actor Capture {
            var imported: [(name: String, data: Data)] = []
            func record(name: String, data: Data) {
                imported.append((name, data))
            }
        }
        let capture = Capture()

        let epubResult = try await Sync.downloadBookFromFolder(
            book: unavailableBook(id: "b1", title: "背影"),
            folder: folder
        ) { path in
            let url = URL(filePath: path)
            await capture.record(name: url.lastPathComponent, data: try Data(contentsOf: url))
        }
        #expect(epubResult == .downloaded)
        #expect(await folder.downloadedNames == ["b1.book.epub"])
        let firstBatch = await capture.imported
        #expect(firstBatch.count == 1)
        #expect(firstBatch[0].name == "背影.epub")
        #expect(String(decoding: firstBatch[0].data, as: UTF8.self) == "epub-bytes")

        let mdResult = try await Sync.downloadBookFromFolder(
            book: unavailableBook(id: "m1", title: "读书笔记", format: .markdown),
            folder: folder
        ) { path in
            let url = URL(filePath: path)
            await capture.record(name: url.lastPathComponent, data: try Data(contentsOf: url))
        }
        #expect(mdResult == .downloaded)
        let secondBatch = await capture.imported
        #expect(secondBatch.count == 2)
        #expect(secondBatch[1].name == "读书笔记.md")

        let missingResult = try await Sync.downloadBookFromFolder(
            book: unavailableBook(id: "absent", title: "未上传"),
            folder: folder
        ) { _ in
            Issue.record("Should not import missing book")
        }
        #expect(missingResult == .notFoundOnRemote)
    }
}
#endif
