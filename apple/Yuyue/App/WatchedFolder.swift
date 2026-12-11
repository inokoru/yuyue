import Foundation

/// 监听一个文件夹: books put in it are taken in the next time 语阅 comes to the front. Each
/// file is taken once — by name, size and date — so one deleted from the shelf stays deleted.
@Observable
final class WatchedFolder {
    /// The folder's name, while there is one.
    private(set) var name: String?
    #if os(macOS)
    /// When true on macOS, watched folder books and ZIP entries are linked in place without copying `original.*`.
    private(set) var linkSource: Bool
    #endif
    private var scanning = false
    private static let bookmarkKey = "watch.bookmark"
    private static let nameKey = "watch.name"
    private static let seenKey = "watch.seen"
    #if os(macOS)
    private static let linkSourceKey = "watch.linkSource"
    #endif

    init() {
        name = UserDefaults.standard.string(forKey: Self.nameKey)
        #if os(macOS)
        linkSource = UserDefaults.standard.bool(forKey: Self.linkSourceKey)
        #endif
    }

    #if os(macOS)
    func setLinkSource(_ enabled: Bool, into library: Library) {
        if !enabled && linkSource {
            persistCurrentFolderBookmark(into: library)
        }
        linkSource = enabled
        UserDefaults.standard.set(enabled, forKey: Self.linkSourceKey)
        syncWatchedScope(into: library)
    }

    /// Persists the current watched folder in `linkedAccess.folders` before releasing the watched
    /// scope so books previously linked from it remain readable across launches.
    private func persistCurrentFolderBookmark(into library: Library) {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        guard let folder = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale) else { return }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        library.linkedAccess.rememberFolder(folder)
    }

    /// Keeps one security-scoped handle active on the watched folder so linked books inside it
    /// remain directly readable by Rust core across launches.
    func syncWatchedScope(into library: Library) {
        guard linkSource, let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else {
            library.linkedAccess.setWatchedFolderScope(nil)
            return
        }
        var stale = false
        guard let folder = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale) else {
            library.linkedAccess.setWatchedFolderScope(nil)
            return
        }
        library.linkedAccess.setWatchedFolderScope(folder)
        if stale, let refreshed = try? folder.bookmarkData(options: .withSecurityScope) {
            UserDefaults.standard.set(refreshed, forKey: Self.bookmarkKey)
        }
    }
    #endif

    struct ChooseSummary: Sendable {
        let folderName: String
        let imported: Int
        let alreadyExisted: Int
        let failures: Int
    }

    /// Starts watching the folder, and takes in what is there already.
    @discardableResult
    func choose(_ url: URL, into library: Library) async throws -> ChooseSummary {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        let data = try url.bookmarkData(options: .withSecurityScope)
        #else
        let data = try DocumentPicker.makeFolderBookmark(for: url)
        #endif
        let displayName = url.lastPathComponent.isEmpty ? url.path(percentEncoded: false) : url.lastPathComponent
        #if os(macOS)
        if linkSource {
            persistCurrentFolderBookmark(into: library)
        }
        #endif
        UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        UserDefaults.standard.set(displayName, forKey: Self.nameKey)
        UserDefaults.standard.removeObject(forKey: Self.seenKey)
        name = displayName
        #if os(macOS)
        syncWatchedScope(into: library)
        #endif
        let outcome = try await scanLiveFolder(url, folderName: displayName, into: library)
        return ChooseSummary(
            folderName: displayName,
            imported: outcome.imported,
            alreadyExisted: outcome.alreadyExisted,
            failures: outcome.failures
        )
    }

    func stop(in library: Library? = nil) {
        #if os(macOS)
        if linkSource, let library {
            persistCurrentFolderBookmark(into: library)
        }
        #endif
        for key in [Self.bookmarkKey, Self.nameKey, Self.seenKey] { UserDefaults.standard.removeObject(forKey: key) }
        name = nil
        #if os(macOS)
        library?.linkedAccess.setWatchedFolderScope(nil)
        #endif
    }

    /// Scans an already-authorized folder URL right after the user chooses it, avoiding
    /// an unnecessary immediate bookmark round-trip and surfacing enumeration errors.
    private func scanLiveFolder(_ folder: URL, folderName: String, into library: Library) async throws -> Library.ImportOutcome {
        guard !scanning else { return Library.ImportOutcome() }
        scanning = true
        defer { scanning = false }
        let entries = try await Self.collectFreshEntriesOffMain(in: folder, existingSeen: [])
        guard !entries.isEmpty else { return Library.ImportOutcome() }
        return await importScanned(entries: entries, folder: folder, folderName: folderName, existingSeen: [], into: library)
    }

    /// Takes in the books put in the folder since last time.
    func scan(into library: Library) async {
        guard !scanning, let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        scanning = true
        defer { scanning = false }
        let existingSeen = Set(UserDefaults.standard.stringArray(forKey: Self.seenKey) ?? [])
        guard let result = await Self.scanFolderOffMain(bookmark: data, existingSeen: existingSeen) else { return }
        if let refreshed = result.refreshedBookmark {
            UserDefaults.standard.set(refreshed, forKey: Self.bookmarkKey)
        }
        guard !result.entries.isEmpty else { return }
        let scoped = result.folder.startAccessingSecurityScopedResource()
        defer { if scoped { result.folder.stopAccessingSecurityScopedResource() } }
        let folderName = result.folder.lastPathComponent.isEmpty ? (name ?? result.folder.path(percentEncoded: false)) : result.folder.lastPathComponent
        _ = await importScanned(entries: result.entries, folder: result.folder, folderName: folderName, existingSeen: existingSeen, into: library)
    }

    private func importScanned(
        entries: [ScannedEntry],
        folder: URL,
        folderName: String,
        existingSeen: Set<String>,
        into library: Library
    ) async -> Library.ImportOutcome {
        let urls = entries.map(\.url)
        #if os(macOS)
        if linkSource {
            library.linkedAccess.rememberFolder(folder)
        }
        let outcome = await library.importFiles(
            urls,
            from: folderName,
            resourceDir: folder,
            linkSource: linkSource,
            coveredByWatchedScope: linkSource,
            source: "other"
        )
        #else
        let outcome = await library.importFiles(urls, from: folderName, resourceDir: folder, source: "other")
        #endif
        let failedPaths = Set(outcome.failedURLs.map { $0.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false) })
        var updatedSeen = existingSeen
        for entry in entries where !failedPaths.contains(entry.url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)) {
            updatedSeen.insert(entry.seenKey)
        }
        UserDefaults.standard.set(Array(updatedSeen), forKey: Self.seenKey)
        return outcome
    }

    private nonisolated struct ScannedEntry: Sendable {
        let url: URL
        let seenKey: String
    }

    private nonisolated struct ScanResult: Sendable {
        let folder: URL
        let refreshedBookmark: Data?
        let entries: [ScannedEntry]
    }

    @concurrent nonisolated private static func collectFreshEntriesOffMain(
        in folder: URL,
        existingSeen: Set<String>
    ) async throws -> [ScannedEntry] {
        let enumerate: (URL) throws -> [ScannedEntry] = { dir in
            // Verify readability upfront so permission errors surface instead of silently returning [].
            _ = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            return Self.enumerateFresh(in: dir, existingSeen: existingSeen)
        }
        #if os(iOS)
        return try DocumentPicker.withCoordinatedRead(folder, options: .withoutChanges, enumerate)
        #else
        return try enumerate(folder)
        #endif
    }

    @concurrent nonisolated private static func scanFolderOffMain(bookmark data: Data, existingSeen: Set<String>) async -> ScanResult? {
        var stale = false
        let folder: URL
        do {
            #if os(macOS)
            folder = try URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale)
            #else
            folder = try URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale)
            #endif
        } catch {
            DocumentPicker.logger.error("WatchedFolder bookmark resolve failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        let refreshed = stale ? (try? folder.bookmarkData(options: .withSecurityScope)) : nil
        let entries = Self.enumerateFresh(in: folder, existingSeen: existingSeen)
        #else
        let refreshed = stale ? (try? DocumentPicker.makeFolderBookmark(for: folder)) : nil
        let entries: [ScannedEntry]
        do {
            entries = try DocumentPicker.withCoordinatedRead(folder, options: .withoutChanges) { dir in
                Self.enumerateFresh(in: dir, existingSeen: existingSeen)
            }
        } catch {
            DocumentPicker.logger.error("WatchedFolder coordinated scan failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        #endif
        return ScanResult(folder: folder, refreshedBookmark: refreshed, entries: entries)
    }

    nonisolated private static func enumerateFresh(in folder: URL, existingSeen: Set<String>) -> [ScannedEntry] {
        var seen = existingSeen
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let keySet = Set(keys)
        let found = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var entries: [ScannedEntry] = []
        while let url = found?.nextObject() as? URL {
            let ext = url.pathExtension.lowercased()
            guard (RemoteFormats.extensions.contains(ext) || ext == "zip"),
                  let values = try? url.resourceValues(forKeys: keySet), values.isRegularFile == true else { continue }
            let key = "\(url.lastPathComponent)|\(values.fileSize ?? 0)|\(Int(values.contentModificationDate?.timeIntervalSince1970 ?? 0))"
            guard seen.insert(key).inserted else { continue }
            entries.append(ScannedEntry(url: url, seenKey: key))
        }
        return entries
    }
}
