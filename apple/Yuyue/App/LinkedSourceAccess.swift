#if os(macOS)
import Foundation
import os
import YuyueCore

/// Persists and activates macOS App Sandbox security-scoped bookmarks for linked source files,
/// linked ZIP archives, and linked folders so Rust core can open them across launches with zero copy.
///
/// Bookmarks are deduplicated by canonical URL path so a ZIP containing K books stores 1 bookmark
/// blob, performs 1 atomic JSON write per batch import, and consumes 1 kernel security scope.
nonisolated final class LinkedSourceAccess: @unchecked Sendable {
    /// Process-wide hook used by background callers (`Sync`, `Snapshots`, `SectionPage`, `TxtLayout`)
    /// that only hold `YuyueCore` rather than `Library`.
    private static let activeInstances = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: WeakRef]())

    private struct WeakRef: @unchecked Sendable {
        weak var value: LinkedSourceAccess?
    }

    private struct StoreFile: Codable {
        /// Canonical file/archive path -> security-scoped bookmark data.
        var urls: [String: Data] = [:]
        /// Book ID -> canonical path key in `urls`.
        var bookPath: [String: String] = [:]
        /// Legacy per-book bookmarks from earlier versions (migrated lazily on access / prune).
        var books: [String: Data] = [:]
        /// Canonical folder path -> security-scoped bookmark data.
        var folders: [String: Data] = [:]

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            urls = try c.decodeIfPresent([String: Data].self, forKey: .urls) ?? [:]
            bookPath = try c.decodeIfPresent([String: String].self, forKey: .bookPath) ?? [:]
            books = try c.decodeIfPresent([String: Data].self, forKey: .books) ?? [:]
            folders = try c.decodeIfPresent([String: Data].self, forKey: .folders) ?? [:]
        }
    }

    private enum StoredTarget {
        case path(String, Data)
        case legacyBook(String, Data)

        var scopeKey: String {
            switch self {
            case .path(let path, _): path
            case .legacyBook(let id, _): "legacy:\(id)"
            }
        }

        var data: Data {
            switch self {
            case .path(_, let data), .legacyBook(_, let data): data
            }
        }
    }

    private let maxActiveBookScopes = 64
    private let storeURL: URL
    private let lock = NSLock()
    private var store: StoreFile
    private var activeScopes: [String: URL] = [:]
    private var activeScopeOrder: [String] = []
    private var activeFolderURLs: [String: URL] = [:]
    private var watchedFolderURL: URL?
    private var allAccessPinCount = 0

    init(dataDir: URL) {
        self.storeURL = dataDir.appending(path: "linked-bookmarks.json")
        if let data = try? Data(contentsOf: storeURL),
           let decoded = try? JSONDecoder().decode(StoreFile.self, from: data) {
            self.store = decoded
        } else {
            self.store = StoreFile()
        }
        Self.register(self)
        activatePersistedFolders()
    }

    deinit {
        Self.unregister(self)
        stopAll()
    }

    private static func register(_ instance: LinkedSourceAccess) {
        activeInstances.withLock { $0[ObjectIdentifier(instance)] = WeakRef(value: instance) }
    }

    private static func unregister(_ instance: LinkedSourceAccess) {
        activeInstances.withLock { _ = $0.removeValue(forKey: ObjectIdentifier(instance)) }
    }

    private static func canonicalKey(_ url: URL) -> String {
        url.standardizedFileURL.path(percentEncoded: false)
    }

    /// Ensures any registered library grants sandbox read access for `bookID` before core reads its source.
    static func ensureActive(forBookID bookID: String) {
        let instances = activeInstances.withLock { $0.values.compactMap(\.value) }
        for inst in instances {
            inst.ensureAccess(forBookID: bookID)
        }
    }

    /// Temporarily grants sandbox read access for every linked book across registered libraries for
    /// the duration of `body` (snapshots / cache stats / pruning), pinning existing LRU scopes so
    /// concurrent reads cannot evict them while `body` runs.
    static func withAllAccess<T>(_ body: () throws -> T) rethrows -> T {
        let instances = activeInstances.withLock { $0.values.compactMap(\.value) }
        var tempScopes: [URL] = []
        for inst in instances {
            inst.pinActiveScopes(true)
            tempScopes.append(contentsOf: inst.acquireTemporaryAllScopes())
        }
        defer {
            for url in tempScopes {
                url.stopAccessingSecurityScopedResource()
            }
            for inst in instances {
                inst.pinActiveScopes(false)
            }
        }
        return try body()
    }

    /// Safely prunes bookmarks no longer referenced by any active or recently-deleted book.
    /// Aborts without modifying anything if either `books()` or `deletedBooks()` throws so a
    /// transient database error can never wipe persisted bookmarks.
    static func pruneForgotten(using core: YuyueCore) {
        let instances = activeInstances.withLock { $0.values.compactMap(\.value) }
        guard instances.contains(where: \.hasBookBookmarks) else { return }
        guard let active = try? core.books(), let deleted = try? core.deletedBooks() else { return }
        let liveIDs = Set(active.map(\.id) + deleted.map(\.id))
        for inst in instances {
            inst.pruneForgottenBookmarks(keeping: liveIDs)
        }
    }

    /// Drops persisted bookmarks for books not in `liveIDs`.
    static func pruneForgotten(keeping liveIDs: Set<String>) {
        let instances = activeInstances.withLock { $0.values.compactMap(\.value) }
        for inst in instances {
            inst.pruneForgottenBookmarks(keeping: liveIDs)
        }
    }

    private var hasBookBookmarks: Bool {
        lock.lock()
        let empty = store.bookPath.isEmpty && store.books.isEmpty
        lock.unlock()
        return !empty
    }

    /// Stores a read-only security-scoped bookmark for one linked file or ZIP archive.
    func remember(url: URL, forBookID bookID: String) {
        rememberBatch([(url: url, bookID: bookID)])
    }

    /// Batch-stores deduplicated read-only security-scoped bookmarks with a single atomic JSON write.
    /// Evicts any stale active scope when a book or URL is re-linked so moved files work immediately.
    func rememberBatch(_ items: [(url: URL, bookID: String)]) {
        guard !items.isEmpty else { return }
        // Create bookmark data at most once per unique canonical path outside the lock.
        var bookmarksByPath: [String: Data] = [:]
        var mappings: [(bookID: String, path: String)] = []
        mappings.reserveCapacity(items.count)
        for (url, bookID) in items {
            let path = Self.canonicalKey(url)
            if bookmarksByPath[path] == nil {
                guard let data = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]) else {
                    continue
                }
                bookmarksByPath[path] = data
            }
            mappings.append((bookID: bookID, path: path))
        }
        guard !mappings.isEmpty else { return }

        var stopped: [URL] = []
        lock.lock()
        for (path, data) in bookmarksByPath {
            store.urls[path] = data
            if let oldURL = activeScopes.removeValue(forKey: path) {
                activeScopeOrder.removeAll { $0 == path }
                stopped.append(oldURL)
            }
        }
        for (bookID, path) in mappings {
            if let prevPath = store.bookPath[bookID], prevPath != path {
                // GC orphaned previous path below if unreferenced.
                store.bookPath[bookID] = path
            } else {
                store.bookPath[bookID] = path
            }
            if store.books.removeValue(forKey: bookID) != nil {
                let legacyKey = "legacy:\(bookID)"
                if let oldLegacy = activeScopes.removeValue(forKey: legacyKey) {
                    activeScopeOrder.removeAll { $0 == legacyKey }
                    stopped.append(oldLegacy)
                }
            }
        }
        stopped.append(contentsOf: gcUnreferencedURLsLocked())
        saveLocked()
        lock.unlock()

        for url in stopped {
            url.stopAccessingSecurityScopedResource()
        }
    }

    /// Stores and activates a read-only security-scoped bookmark for a linked folder (covers all books inside).
    func rememberFolder(_ url: URL) {
        guard let data = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]) else {
            return
        }
        let key = Self.canonicalKey(url)
        lock.lock()
        store.folders[key] = data
        let staleActive = activeFolderURLs.removeValue(forKey: key)
        saveLocked()
        lock.unlock()
        staleActive?.stopAccessingSecurityScopedResource()
        _ = activateFolder(key: key, data: data)
    }

    /// Holds an active scope for the currently watched folder while watched-folder link mode is on.
    func setWatchedFolderScope(_ url: URL?) {
        let started: URL? = if let url, url.startAccessingSecurityScopedResource() { url } else { nil }
        lock.lock()
        let previous = watchedFolderURL
        watchedFolderURL = started
        lock.unlock()
        previous?.stopAccessingSecurityScopedResource()
    }

    /// Resolves and activates the security-scoped bookmark for `bookID` if present (bounded LRU).
    func ensureAccess(forBookID bookID: String) {
        lock.lock()
        guard let target = storedTargetLocked(forBookID: bookID) else {
            lock.unlock()
            return
        }
        let scopeKey = target.scopeKey
        if activeScopes[scopeKey] != nil {
            touchLocked(scopeKey)
            lock.unlock()
            return
        }
        lock.unlock()

        guard let (resolved, refreshed) = Self.resolveAndStart(data: target.data) else { return }

        var evicted: URL?
        var releaseResolved = false
        lock.lock()
        let stillTracked = targetStillTrackedLocked(target)
        if !stillTracked {
            releaseResolved = true
        } else {
            if let refreshed {
                updateTargetDataLocked(target, refreshed: refreshed)
                saveLocked()
            }
            if activeScopes[scopeKey] != nil {
                releaseResolved = true
            } else {
                activeScopes[scopeKey] = resolved
                touchLocked(scopeKey)
                if allAccessPinCount == 0 && activeScopeOrder.count > maxActiveBookScopes {
                    let oldest = activeScopeOrder.removeFirst()
                    evicted = activeScopes.removeValue(forKey: oldest)
                }
            }
        }
        lock.unlock()

        if releaseResolved {
            resolved.stopAccessingSecurityScopedResource()
        }
        evicted?.stopAccessingSecurityScopedResource()
    }

    /// Drops stored and active bookmarks for book IDs not present in `liveIDs`.
    func pruneForgottenBookmarks(keeping liveIDs: Set<String>) {
        var dropped: [URL] = []
        lock.lock()
        let staleMapped = store.bookPath.keys.filter { !liveIDs.contains($0) }
        let staleLegacy = store.books.keys.filter { !liveIDs.contains($0) }
        if !staleMapped.isEmpty || !staleLegacy.isEmpty {
            for id in staleMapped {
                store.bookPath.removeValue(forKey: id)
            }
            for id in staleLegacy {
                store.books.removeValue(forKey: id)
                let legacyKey = "legacy:\(id)"
                if let url = activeScopes.removeValue(forKey: legacyKey) {
                    activeScopeOrder.removeAll { $0 == legacyKey }
                    dropped.append(url)
                }
            }
            dropped.append(contentsOf: gcUnreferencedURLsLocked())
            saveLocked()
        }
        lock.unlock()
        for url in dropped {
            url.stopAccessingSecurityScopedResource()
        }
    }

    func forget(bookID: String) {
        var dropped: [URL] = []
        lock.lock()
        var changed = false
        if store.bookPath.removeValue(forKey: bookID) != nil {
            changed = true
            dropped.append(contentsOf: gcUnreferencedURLsLocked())
        }
        if store.books.removeValue(forKey: bookID) != nil {
            changed = true
            let legacyKey = "legacy:\(bookID)"
            if let url = activeScopes.removeValue(forKey: legacyKey) {
                activeScopeOrder.removeAll { $0 == legacyKey }
                dropped.append(url)
            }
        }
        if changed { saveLocked() }
        lock.unlock()
        for url in dropped {
            url.stopAccessingSecurityScopedResource()
        }
    }

    func stopAll() {
        lock.lock()
        let books = Array(activeScopes.values)
        let folders = Array(activeFolderURLs.values)
        let watched = watchedFolderURL
        activeScopes.removeAll()
        activeScopeOrder.removeAll()
        activeFolderURLs.removeAll()
        watchedFolderURL = nil
        lock.unlock()
        for url in books { url.stopAccessingSecurityScopedResource() }
        for url in folders { url.stopAccessingSecurityScopedResource() }
        watched?.stopAccessingSecurityScopedResource()
    }

    // MARK: - Internal helpers

    private func pinActiveScopes(_ pin: Bool) {
        var evicted: [URL] = []
        lock.lock()
        if pin {
            allAccessPinCount += 1
        } else {
            allAccessPinCount = max(0, allAccessPinCount - 1)
            if allAccessPinCount == 0 {
                while activeScopeOrder.count > maxActiveBookScopes {
                    let oldest = activeScopeOrder.removeFirst()
                    if let url = activeScopes.removeValue(forKey: oldest) {
                        evicted.append(url)
                    }
                }
            }
        }
        lock.unlock()
        for url in evicted {
            url.stopAccessingSecurityScopedResource()
        }
    }

    /// Resolves and starts security-scoped access for every unique stored bookmark not already active.
    private func acquireTemporaryAllScopes() -> [URL] {
        lock.lock()
        var pending: [StoredTarget] = []
        for (path, data) in store.urls where activeScopes[path] == nil {
            pending.append(.path(path, data))
        }
        for (id, data) in store.books where store.bookPath[id] == nil && activeScopes["legacy:\(id)"] == nil {
            pending.append(.legacyBook(id, data))
        }
        lock.unlock()

        var opened: [URL] = []
        var refreshedTargets: [(StoredTarget, Data)] = []
        for target in pending {
            guard let (resolved, refreshed) = Self.resolveAndStart(data: target.data) else { continue }
            opened.append(resolved)
            if let refreshed {
                refreshedTargets.append((target, refreshed))
            }
        }
        if !refreshedTargets.isEmpty {
            lock.lock()
            var changed = false
            for (target, data) in refreshedTargets where targetStillTrackedLocked(target) {
                updateTargetDataLocked(target, refreshed: data)
                changed = true
            }
            if changed { saveLocked() }
            lock.unlock()
        }
        return opened
    }

    private func activatePersistedFolders() {
        lock.lock()
        let folders = store.folders
        lock.unlock()
        for (key, data) in folders {
            _ = activateFolder(key: key, data: data)
        }
    }

    @discardableResult
    private func activateFolder(key: String, data: Data) -> Bool {
        lock.lock()
        if activeFolderURLs[key] != nil {
            lock.unlock()
            return true
        }
        lock.unlock()
        guard let (resolved, refreshed) = Self.resolveAndStart(data: data) else { return false }
        var releaseResolved = false
        lock.lock()
        if store.folders[key] == nil {
            releaseResolved = true
        } else {
            if let refreshed {
                store.folders[key] = refreshed
                saveLocked()
            }
            if activeFolderURLs[key] != nil {
                releaseResolved = true
            } else {
                activeFolderURLs[key] = resolved
            }
        }
        lock.unlock()
        if releaseResolved {
            resolved.stopAccessingSecurityScopedResource()
        }
        return true
    }

    private static func resolveAndStart(data: Data) -> (url: URL, refreshed: Data?)? {
        var stale = false
        guard let resolved = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale),
              resolved.startAccessingSecurityScopedResource() else {
            return nil
        }
        let refreshed = stale
            ? (try? resolved.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]))
            : nil
        return (resolved, refreshed)
    }

    private func storedTargetLocked(forBookID bookID: String) -> StoredTarget? {
        if let path = store.bookPath[bookID], let data = store.urls[path] {
            return .path(path, data)
        }
        if let data = store.books[bookID] {
            return .legacyBook(bookID, data)
        }
        return nil
    }

    private func targetStillTrackedLocked(_ target: StoredTarget) -> Bool {
        switch target {
        case .path(let path, _): store.urls[path] != nil
        case .legacyBook(let id, _): store.books[id] != nil
        }
    }

    private func updateTargetDataLocked(_ target: StoredTarget, refreshed: Data) {
        switch target {
        case .path(let path, _): store.urls[path] = refreshed
        case .legacyBook(let id, _): store.books[id] = refreshed
        }
    }

    private func gcUnreferencedURLsLocked() -> [URL] {
        let referenced = Set(store.bookPath.values)
        let unused = store.urls.keys.filter { !referenced.contains($0) }
        var stopped: [URL] = []
        for path in unused {
            store.urls.removeValue(forKey: path)
            if let url = activeScopes.removeValue(forKey: path) {
                activeScopeOrder.removeAll { $0 == path }
                stopped.append(url)
            }
        }
        return stopped
    }

    private func touchLocked(_ scopeKey: String) {
        activeScopeOrder.removeAll { $0 == scopeKey }
        activeScopeOrder.append(scopeKey)
    }

    private func saveLocked() {
        guard let encoded = try? JSONEncoder().encode(store) else { return }
        try? encoded.write(to: storeURL, options: .atomic)
    }
}
#endif
