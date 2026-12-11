import Foundation
import Testing
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif
@testable import Yuyue

@MainActor
@Suite(.serialized)
struct DocumentPickerTests {
    private func makeScratchDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "yuyue-picker-test-\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func withScratchLibrary(_ body: (Library, URL) async throws -> Void) async throws {
        let root = try makeScratchDir("lib")
        let libDir = root.appending(path: "library", directoryHint: .isDirectory)
        let defaults = UserDefaults.standard
        let oldDebugLib = defaults.object(forKey: "debugLibrary")
        let oldWatchBookmark = defaults.object(forKey: "watch.bookmark")
        let oldWatchName = defaults.object(forKey: "watch.name")
        let oldWatchSeen = defaults.object(forKey: "watch.seen")
        defaults.set(libDir.path(percentEncoded: false), forKey: "debugLibrary")
        defaults.removeObject(forKey: "watch.bookmark")
        defaults.removeObject(forKey: "watch.name")
        defaults.removeObject(forKey: "watch.seen")
        defer {
            if let oldDebugLib { defaults.set(oldDebugLib, forKey: "debugLibrary") } else { defaults.removeObject(forKey: "debugLibrary") }
            if let oldWatchBookmark { defaults.set(oldWatchBookmark, forKey: "watch.bookmark") } else { defaults.removeObject(forKey: "watch.bookmark") }
            if let oldWatchName { defaults.set(oldWatchName, forKey: "watch.name") } else { defaults.removeObject(forKey: "watch.name") }
            if let oldWatchSeen { defaults.set(oldWatchSeen, forKey: "watch.seen") } else { defaults.removeObject(forKey: "watch.seen") }
            try? FileManager.default.removeItem(at: root)
        }
        let library = try Library()
        try await body(library, root)
    }

    @Test func `sanitized file content types strip folders deduplicate and keep fallback`() {
        let cleaned = DocumentPicker.sanitizedFileContentTypes([.epub, .folder, .plainText, .epub, .pdf, .folder])
        #expect(cleaned == [.epub, .plainText, .pdf])

        #expect(DocumentPicker.sanitizedFileContentTypes([]) == [.item])
        #expect(DocumentPicker.sanitizedFileContentTypes([.folder]) == [.item])
    }

    @Test func `Info plist registers TXT and ZIP document types for Files sharing`() throws {
        let bundle = Bundle(for: BundleProbe.self)
        // Host app bundle holds the app's Info.plist when running inside the app test host.
        let appBundle = Bundle.main
        let docTypes = try #require(appBundle.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]])
        let allUTIs = Set(docTypes.flatMap { ($0["LSItemContentTypes"] as? [String]) ?? [] })

        #expect(allUTIs.contains("public.plain-text"))
        #expect(allUTIs.contains("public.text"))
        #expect(allUTIs.contains("public.utf8-plain-text"))
        #expect(allUTIs.contains("org.idpf.epub-container"))
        #expect(allUTIs.contains("com.adobe.pdf"))
        #expect(allUTIs.contains("net.daringfireball.markdown"))
        #expect(allUTIs.contains("public.zip-archive"))
        #expect(allUTIs.contains("app.yuyue.snapshot"))
        #expect(appBundle.object(forInfoDictionaryKey: "LSSupportsOpeningDocumentsInPlace") as? Bool == true)
        #expect(appBundle.object(forInfoDictionaryKey: "UIFileSharingEnabled") as? Bool == true)
        #expect(appBundle.object(forInfoDictionaryKey: "UISupportsDocumentBrowser") as? Bool == false)
        _ = bundle
    }

    #if os(iOS)
    @Test func `iOS import types exclude folders and construct UIDocumentPicker without throwing`() {
        #expect(!Library.iOSImportTypes.contains(.folder))
        #expect(Library.iOSImportTypes.contains(.plainText))
        #expect(Library.iOSImportTypes.contains(.epub))
        #expect(Library.iOSImportTypes.contains(.pdf))
        #expect(Library.iOSImportTypes.contains(.zip))
        #expect(Library.iOSImportTypes.contains(.yuyueSnapshot))

        let filePicker = DocumentPicker.makePicker(
            mode: .files(contentTypes: Library.iOSImportTypes, allowsMultipleSelection: true)
        )
        #expect(filePicker.allowsMultipleSelection)

        // Passing `.folder` mixed with file types must safely strip `.folder` for `asCopy: true`.
        let mixedPicker = DocumentPicker.makePicker(
            mode: .files(contentTypes: [.folder, .plainText], allowsMultipleSelection: false)
        )
        #expect(!mixedPicker.allowsMultipleSelection)

        let folderPicker = DocumentPicker.makePicker(mode: .folder)
        #expect(!folderPicker.allowsMultipleSelection)

        // Wrapped FileProvider/Cocoa permission error resolves to clear iOS message.
        let underlying = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: [NSUnderlyingErrorKey: underlying])
        #expect(Library.isPermissionDenied(wrapped))
        #expect(Library.message(for: wrapped) == String(localized: "没有权限读取这个文件，请重新从「导入」选择"))
    }

    @Test func `ActiveSession retains delegate delivers picked URLs and reports empty selection`() {
        let baseCount = DocumentPicker.ActiveSession.activeCount

        // 1. Non-empty pick delivers URLs, dismisses binding, and releases session.
        let picker1 = DocumentPicker.makePicker(mode: .files(contentTypes: [.plainText], allowsMultipleSelection: true))
        var dismissed1 = false
        var picked1: [URL] = []
        var failure1: Error?
        let expectedURL = URL(filePath: "/tmp/sample.txt")
        let session1 = DocumentPicker.ActiveSession(
            picker: picker1,
            modeLabel: "test-pick",
            onDismissBinding: { dismissed1 = true },
            onPick: { picked1 = $0 },
            onFailure: { failure1 = $0 }
        )
        picker1.delegate = session1
        #expect(DocumentPicker.ActiveSession.activeCount == baseCount + 1)
        session1.documentPicker(picker1, didPickDocumentsAt: [expectedURL])
        #expect(dismissed1)
        #expect(picked1 == [expectedURL])
        #expect(failure1 == nil)
        #expect(DocumentPicker.ActiveSession.activeCount == baseCount)

        // 2. Empty pick surfaces DocumentPickerError.emptySelection instead of silence.
        let picker2 = DocumentPicker.makePicker(mode: .folder)
        var dismissed2 = false
        var failure2: Error?
        let session2 = DocumentPicker.ActiveSession(
            picker: picker2,
            modeLabel: "test-empty",
            onDismissBinding: { dismissed2 = true },
            onPick: { _ in Issue.record("onPick should not run for empty URLs") },
            onFailure: { failure2 = $0 }
        )
        picker2.delegate = session2
        session2.documentPicker(picker2, didPickDocumentsAt: [])
        #expect(dismissed2)
        #expect(failure2 as? DocumentPickerError == .emptySelection)
        #expect(DocumentPicker.ActiveSession.activeCount == baseCount)

        // 3. Cancellation resets binding without firing an error.
        let picker3 = DocumentPicker.makePicker(mode: .folder)
        var dismissed3 = false
        var failure3: Error?
        let session3 = DocumentPicker.ActiveSession(
            picker: picker3,
            modeLabel: "test-cancel",
            onDismissBinding: { dismissed3 = true },
            onPick: { _ in Issue.record("onPick should not run on cancel") },
            onFailure: { failure3 = $0 }
        )
        picker3.delegate = session3
        session3.documentPickerWasCancelled(picker3)
        #expect(dismissed3)
        #expect(failure3 == nil)
        #expect(DocumentPicker.ActiveSession.activeCount == baseCount)
    }

    @Test func `iOS importFiles imports TXT gives feedback on duplicate and surfaces errors`() async throws {
        try await withScratchLibrary { library, root in
            // Empty selection must surface an alert instead of failing silently.
            let emptyOutcome = await library.importFiles([])
            #expect(emptyOutcome.imported == 0)
            #expect(library.alert != nil)
            library.alert = nil

            // Simulate a UIDocumentPickerViewController(asCopy: true) temporary inbox file.
            let inboxDir = FileManager.default.temporaryDirectory
                .appending(path: "app.yuyue.Yuyue-Inbox", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)
            let copiedTxt = inboxDir.appending(path: "demo-\(UUID().uuidString).txt")
            let content = "第一章 开始\n这是一段用于验证 iOS 本地 TXT 导入的测试文本。\n"
            try content.write(to: copiedTxt, atomically: true, encoding: .utf8)

            let first = await library.importFiles([copiedTxt])
            #expect(first.imported == 1)
            #expect(first.failures == 0)
            #expect(library.alert == nil)
            #expect(library.books.count == 1)
            #expect(library.toast != nil)
            // Picker temporary inbox copy should be cleaned up after import.
            #expect(!FileManager.default.fileExists(atPath: copiedTxt.path(percentEncoded: false)))

            // Re-importing the same content from a regular file must show feedback instead of silence.
            let duplicateTxt = root.appending(path: "same.txt")
            try content.write(to: duplicateTxt, atomically: true, encoding: .utf8)
            let second = await library.importFiles([duplicateTxt])
            #expect(second.imported == 0)
            #expect(second.alreadyExisted == 1)
            #expect(library.alert == nil)
            #expect(library.toast?.title == String(localized: "这本书已在书架上"))
            // Non-inbox source file must remain untouched.
            #expect(FileManager.default.fileExists(atPath: duplicateTxt.path(percentEncoded: false)))

            // Importing a missing file must populate alert and failedURLs.
            let missing = root.appending(path: "missing.txt")
            let bad = await library.importFiles([missing])
            #expect(bad.failures == 1)
            #expect(bad.failedURLs.contains(missing))
            #expect(library.alert != nil)
        }
    }

    @Test func `WatchedFolder choose persists folder name imports TXT and handles empty folder`() async throws {
        try await withScratchLibrary { library, root in
            let watchDir = root.appending(path: "我的书库文件夹", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
            let txtFile = watchDir.appending(path: "测试小说.txt")
            try "第一回 进京\n春风吹过长街，书页沙沙作响。\n".write(to: txtFile, atomically: true, encoding: .utf8)

            let summary = try await library.watched.choose(watchDir, into: library)
            #expect(library.watched.name == "我的书库文件夹")
            #expect(summary.folderName == "我的书库文件夹")
            #expect(summary.imported == 1)
            #expect(summary.failures == 0)
            #expect(library.books.count == 1)

            // Switching to an empty folder updates name cleanly without errors.
            let emptyDir = root.appending(path: "空目录", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
            let emptySummary = try await library.watched.choose(emptyDir, into: library)
            #expect(library.watched.name == "空目录")
            #expect(emptySummary.imported == 0)
            #expect(emptySummary.failures == 0)

            library.watched.stop()
            #expect(library.watched.name == nil)
        }
    }
    #endif
}

private final class BundleProbe {}
