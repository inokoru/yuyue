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

    /// Starts watching the folder, and takes in what is there already.
    func choose(_ url: URL, into library: Library) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        let data = try url.bookmarkData(options: .withSecurityScope)
        #else
        let data = try url.bookmarkData()
        #endif
        #if os(macOS)
        if linkSource {
            persistCurrentFolderBookmark(into: library)
        }
        #endif
        UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        UserDefaults.standard.set(url.lastPathComponent, forKey: Self.nameKey)
        UserDefaults.standard.removeObject(forKey: Self.seenKey)
        name = url.lastPathComponent
        #if os(macOS)
        syncWatchedScope(into: library)
        #endif
        await scan(into: library)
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
        guard !result.fresh.isEmpty else { return }
        UserDefaults.standard.set(Array(result.updatedSeen), forKey: Self.seenKey)
        let scoped = result.folder.startAccessingSecurityScopedResource()
        defer { if scoped { result.folder.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        if linkSource {
            library.linkedAccess.rememberFolder(result.folder)
        }
        await library.importFiles(
            result.fresh,
            from: result.folder.lastPathComponent,
            resourceDir: result.folder,
            linkSource: linkSource,
            coveredByWatchedScope: linkSource,
            source: "other"
        )
        #else
        await library.importFiles(result.fresh, from: result.folder.lastPathComponent, resourceDir: result.folder, source: "other")
        #endif
    }

    private nonisolated struct ScanResult: Sendable {
        let folder: URL
        let refreshedBookmark: Data?
        let fresh: [URL]
        let updatedSeen: Set<String>
    }

    @concurrent nonisolated private static func scanFolderOffMain(bookmark data: Data, existingSeen: Set<String>) async -> ScanResult? {
        var stale = false
        #if os(macOS)
        let resolved = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale)
        #else
        let resolved = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale)
        #endif
        guard let folder = resolved else { return nil }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        let refreshed = stale ? (try? folder.bookmarkData(options: .withSecurityScope)) : nil
        #else
        let refreshed = stale ? (try? folder.bookmarkData()) : nil
        #endif

        var seen = existingSeen
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let keySet = Set(keys)
        let found = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var fresh: [URL] = []
        while let url = found?.nextObject() as? URL {
            let ext = url.pathExtension.lowercased()
            guard (RemoteFormats.extensions.contains(ext) || ext == "zip"),
                  let values = try? url.resourceValues(forKeys: keySet), values.isRegularFile == true else { continue }
            let key = "\(url.lastPathComponent)|\(values.fileSize ?? 0)|\(Int(values.contentModificationDate?.timeIntervalSince1970 ?? 0))"
            guard seen.insert(key).inserted else { continue }
            fresh.append(url)
        }
        return ScanResult(folder: folder, refreshedBookmark: refreshed, fresh: fresh, updatedSeen: seen)
    }
}
