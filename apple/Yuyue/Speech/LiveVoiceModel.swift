import Foundation
import YuyueCore

/// Global runtime handle (`core`, `dataDir`) & shared verified archive unpack helper
/// used by offline Kokoro TTS, Cohere ASR, and VoiceCard storage.
nonisolated enum LiveVoiceModel {
    static let ready = Notification.Name("yuyue.liveVoiceReady")

    private static let held = Mutex<(core: YuyueCore, dataDir: URL)?>(nil)

    static var context: (core: YuyueCore, dataDir: URL)? {
        held.withLock { $0 }
    }

    #if DEBUG
    @discardableResult
    static func swapContext(_ next: (core: YuyueCore, dataDir: URL)?) -> (core: YuyueCore, dataDir: URL)? {
        held.withLock {
            let previous = $0
            $0 = next
            return previous
        }
    }
    #endif

    /// Registers offline voice resources (Kokoro lexicon & voices).
    static func register(_ core: YuyueCore, _ dataDir: URL) {
        KokoroModel.register(core, dataDir)
    }

    /// Binds global `(core, dataDir)` when the library opens and refreshes offline Kokoro state asynchronously.
    static func attach(core: YuyueCore, dataDir: URL) {
        held.withLock { $0 = (core, dataDir) }
        Task { @MainActor in
            await Self.registerAsync(core, dataDir)
            KokoroDownload.shared.refresh()
            NeuTtsDownload.shared.refresh()
            PokkaDownload.shared.refresh()
            MiliDownload.shared.refresh()
        }
    }

    @concurrent static func registerAsync(_ core: YuyueCore, _ dataDir: URL) async {
        register(core, dataDir)
    }

    /// Downloads, verifies, and unpacks a model archive with mirror fallback and HTTP Range resume.
    @concurrent
    static func ensureArchive(
        into target: URL,
        folderName: String,
        defaultURL: URL,
        digest: String,
        debugKey: String,
        expectedBytes: Int64,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let dir = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let partFile = dir.appending(path: ".\(folderName).zip.part")
        let alreadyOnDisk = ModelDownload.fileSize(partFile) ?? 0
        let free = (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        if let free, free + alreadyOnDisk < expectedBytes * 2 {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let assetName = defaultURL.lastPathComponent
        var urls = ModelDownload.candidateURLs(for: assetName, officialURL: defaultURL)
        var want: String? = digest.isEmpty ? nil : digest
        #if DEBUG
        if let override = UserDefaults.standard.string(forKey: debugKey), !override.isEmpty,
           let local = debugURL(override) ?? URL(string: override) {
            urls = [local]
            want = nil
        }
        #endif
        try await ModelDownload.downloadWithResume(
            urls: urls,
            to: partFile,
            expectedBytes: expectedBytes,
            expectedBlake3: want
        ) { done, total in
            let denom = max(total, expectedBytes, 1)
            progress(min(0.96, max(0, Double(done) / Double(denom) * 0.96)))
        }
        progress(0.97)
        let unpack = dir.appending(path: "unpack-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: unpack) }
        try unpackModel(zip: partFile.path(percentEncoded: false), to: unpack.path(percentEncoded: false))
        progress(0.99)
        let nested = unpack.appending(path: folderName, directoryHint: .isDirectory)
        let source = FileManager.default.fileExists(atPath: nested.path(percentEncoded: false)) ? nested : unpack
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: source, to: target)
        try? FileManager.default.removeItem(at: partFile)
        progress(1.0)
    }
}
