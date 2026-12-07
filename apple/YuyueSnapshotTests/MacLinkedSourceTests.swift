#if os(macOS)
import Foundation
import Testing
import WebKit
import YuyueCore
@testable import Yuyue

@MainActor
struct MacLinkedSourceTests {
    private func tempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "yuyue-mac-link-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func repoRoot() -> URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test func `linking standalone file and zip entries avoids copying originals into library`() async throws {
        let root = try tempDir("zip")
        defer { try? FileManager.default.removeItem(at: root) }

        let dataDir = root.appending(path: "library", directoryHint: .isDirectory)
        let booksDir = root.appending(path: "external-books", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: booksDir, withIntermediateDirectories: true)

        let fixtureDir = repoRoot().appending(path: "fixtures/books", directoryHint: .isDirectory)
        let epubSource = booksDir.appending(path: "edge-cases.epub")
        let txtSource = booksDir.appending(path: "story.txt")
        let pdfSource = booksDir.appending(path: "sample.pdf")
        try FileManager.default.copyItem(at: fixtureDir.appending(path: "edge-cases.epub"), to: epubSource)
        try FileManager.default.copyItem(at: fixtureDir.appending(path: "sample.pdf"), to: pdfSource)
        try "第一章 启程\n清晨的雾慢慢散开。\n".write(to: txtSource, atomically: true, encoding: .utf8)

        let core = try YuyueCore.open(dataDir: dataDir.path(percentEncoded: false), deviceName: "Mac", platform: "macos")

        // Link standalone TXT and PDF directly without keeping original.*
        let linkedTxt = try await Library.importBook(core, path: txtSource.path(percentEncoded: false), linkSource: true)
        let linkedPdf = try await Library.importBook(core, path: pdfSource.path(percentEncoded: false), linkSource: true)
        #expect(core.isLinkedBook(bookId: linkedTxt.id))
        #expect(core.isLinkedBook(bookId: linkedPdf.id))
        #expect(!FileManager.default.fileExists(atPath: dataDir.appending(path: "books/\(linkedTxt.id)/original.txt").path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: dataDir.appending(path: "books/\(linkedPdf.id)/original.pdf").path(percentEncoded: false)))
        #expect(try core.sourceFile(bookId: linkedTxt.id) == txtSource.path(percentEncoded: false))
        #expect(try core.originalFile(bookId: linkedPdf.id) == pdfSource.path(percentEncoded: false))

        // Build a ZIP archive with macOS /usr/bin/zip containing TXT + EPUB and link its entries
        let zipFile = booksDir.appending(path: "novels.zip")
        let proc = Process()
        proc.executableURL = URL(filePath: "/usr/bin/zip")
        proc.currentDirectoryURL = booksDir
        proc.arguments = ["-q", zipFile.path(percentEncoded: false), "edge-cases.epub", "story.txt"]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let inspected = try core.inspectBookArchive(path: zipFile.path(percentEncoded: false))
        #expect(!inspected.hasAudio)
        #expect(inspected.entries.count == 2)

        let epubEntry = try #require(inspected.entries.first { $0.name.hasSuffix(".epub") })
        let linkedZipEpub = try await Library.linkZipEntry(
            core,
            archivePath: zipFile.path(percentEncoded: false),
            entryName: epubEntry.entry,
            entryIndex: epubEntry.index
        )
        #expect(core.isLinkedBook(bookId: linkedZipEpub.id))
        #expect(!FileManager.default.fileExists(atPath: dataDir.appending(path: "books/\(linkedZipEpub.id)/original.epub").path(percentEncoded: false)))
        #expect(try core.sourceFile(bookId: linkedZipEpub.id) == zipFile.path(percentEncoded: false))

        // Serve an embedded image from the ZIP-linked EPUB on demand via core materialization cache
        let served = core.serve(
            path: "/book/\(linkedZipEpub.id)/r/OEBPS/images/dot.png",
            geometry: PageGeometry(paging: .native, margin: 20, top: 50, bottom: 80, columns: 1, reducedMotion: false)
        )
        if case .bytes(let data, _) = served {
            #expect(data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        } else {
            Issue.record("Expected PNG bytes served from ZIP-linked EPUB, got \(served)")
        }

        // Deleting a linked book must never remove the original source file or ZIP
        try core.deleteBook(id: linkedTxt.id)
        try core.deleteBook(id: linkedZipEpub.id)
        #expect(FileManager.default.fileExists(atPath: txtSource.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: zipFile.path(percentEncoded: false)))
    }

    @Test func `linked source access persists and clears bookmark entries cleanly`() throws {
        let root = try tempDir("bookmarks")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "book.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)

        let access = LinkedSourceAccess(dataDir: root)
        access.remember(url: file, forBookID: "abc123")
        access.ensureAccess(forBookID: "abc123")
        access.forget(bookID: "abc123")
        access.stopAll()
    }

    @Test func `missing section fails WKWebView navigation and surfaces error instead of hanging`() async throws {
        let root = try tempDir("section-fail")
        defer { try? FileManager.default.removeItem(at: root) }

        let dataDir = root.appending(path: "library", directoryHint: .isDirectory)
        let src = root.appending(path: "gone.txt")
        try "第一章 测试\n\n正文第一句。\n".write(to: src, atomically: true, encoding: .utf8)

        let core = try YuyueCore.open(dataDir: dataDir.path(percentEncoded: false), deviceName: "Mac", platform: "macos")
        let book = try core.linkBook(path: src.path(percentEncoded: false))
        // Evict section cache and remove linked source so sectionDocument genuinely fails with NotFound.
        let pack = dataDir.appending(path: "books/\(book.id)/sections.pak")
        try FileManager.default.removeItem(at: pack)
        try FileManager.default.removeItem(at: src)

        let schemeHandler = SchemeHandler()
        let messages = MessageProxy()
        let config = WKWebViewConfiguration.reader(schemeHandler: schemeHandler, messages: messages)
        schemeHandler.bind(core: core, bookID: book.id) {
            PageGeometry(paging: .snap, margin: 24, top: 56, bottom: 88, columns: 1, reducedMotion: false)
        }
        let page = SectionPage(configuration: config, background: .white)

        let receivedMessage: String? = await withCheckedContinuation { cont in
            var resumed = false
            page.onLoadFailure = { _, message in
                guard !resumed else { return }
                resumed = true
                cont.resume(returning: message)
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                guard !resumed else { return }
                resumed = true
                cont.resume(returning: nil)
            }
            page.load(bookID: book.id, section: 0, target: .start)
        }

        let message = try #require(receivedMessage, "WKWebView section load failure must invoke onLoadFailure instead of stalling")
        #expect(!message.isEmpty)
        #expect(!message.contains("NSURLErrorDomain"))
    }
}
#endif
