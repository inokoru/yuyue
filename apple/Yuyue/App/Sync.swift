import AuthenticationServices
import Foundation
import Network
import Security
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif
import YuyueCore

/// 同步, with no server of ours: every device keeps one file in a folder the user owns (a WebDAV
/// share, a folder in iCloud Drive, or 语阅's hidden folder on their Google Drive) holding every change it knows of, and reads the others'.
/// The operation log merges in any order (store.rs), so nothing here has to be careful about who
/// writes first.
@Observable
final class Sync {
    enum Method: String, CaseIterable {
        case none, icloud, webdav, s3, googleDrive, oneDrive
    }

    static func ago(_ date: Date) -> String {
        let s = Date().timeIntervalSince(date)
        if s < 60 { return String(localized: "刚刚") }
        if s < 3600 { return String(localized: "\(Int(s / 60)) 分钟前") }
        if Calendar.current.isDateInToday(date) { return String(localized: "今天 ") + date.formatted(.dateTime.hour().minute()) }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "昨天 ") + date.formatted(.dateTime.hour().minute()) }
        return date.formatted(.dateTime.month().day())
    }

    static func deviceSymbol(_ platform: String) -> String {
        switch platform {
        case "ios": "iphone"
        case "ipados": "ipad"
        case "android": "smartphone"
        default: "laptopcomputer"
        }
    }

    nonisolated enum BookDownloadResult: Equatable, Sendable {
        case downloaded
        case alreadyDownloading
        case notConfigured
        case notFoundOnRemote
        case downloadingInICloud
        case cancelled
        case failed(String)
    }

    enum State: Equatable {
        case idle
        case syncing
        case failed(String)
    }

    private(set) var state = State.idle
    private(set) var needsReauth = false
    private(set) var lastSynced: Date?
    private(set) var devices: [DeviceInfo] = []
    /// Book IDs currently being downloaded on demand from the sync folder.
    private(set) var downloadingBooks: Set<String> = []
    /// Bumped whenever the sync target changes so views observing computed settings (`webdav`, `chosenFolder`) refresh.
    private(set) var targetRevision = 0 {
        didSet { refreshIsOn() }
    }
    var method: Method {
        didSet {
            UserDefaults.standard.set(method.rawValue, forKey: Keys.method)
            refreshIsOn()
        }
    }
    /// Cached sync active flag so SwiftUI view bodies never trigger Keychain/FileManager IPC on every hover or redraw.
    private(set) var isOn = false

    nonisolated static let foregroundMinInterval: TimeInterval = 2 * 60
    nonisolated static let keepUpInterval: Duration = .seconds(30 * 60)
    nonisolated static let exitFlushTimeout: Duration = .seconds(3)

    nonisolated static func shouldRunForegroundSync(now: Date, lastSynced: Date?, dirty: Bool) -> Bool {
        if dirty { return true }
        guard let lastSynced else { return true }
        return now.timeIntervalSince(lastSynced) >= foregroundMinInterval
    }

    @ObservationIgnored private let core: YuyueCore
    /// Changes from other devices arrived.
    @ObservationIgnored var changed: (() -> Void)?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var pendingSync = false
    @ObservationIgnored private var pendingForce = false
    @ObservationIgnored private var preparedTargetKey: String?
    @ObservationIgnored private var bookDownloadTasks: [String: Task<BookDownloadResult, Never>] = [:]
    #if os(iOS)
    /// 书文件 only go over Wi-Fi on the phone.
    @ObservationIgnored private let network = NWPathMonitor()
    #endif

    init(core: YuyueCore) {
        self.core = core
        method = UserDefaults.standard.string(forKey: Keys.method).flatMap(Method.init) ?? .none
        lastSynced = UserDefaults.standard.object(forKey: Keys.last) as? Date
        refreshIsOn()
        loadDevices()
        #if os(iOS)
        network.start(queue: .global(qos: .utility))
        #endif
    }

    private func refreshIsOn() {
        isOn = folder != nil
    }

    /// 同步这些: what this device neither sends nor takes. Books, collections and the device
    /// list always go.
    private(set) var leftOut: Set<String> = Set(UserDefaults.standard.stringArray(forKey: Keys.leftOut) ?? [])

    func includes(_ part: SyncPart) -> Bool { !leftOut.contains(Self.name(part)) }

    /// Turning a part back on reads every device's file again from the start (`exchange`).
    func include(_ part: SyncPart, _ on: Bool) {
        if on { leftOut.remove(Self.name(part)) } else { leftOut.insert(Self.name(part)) }
        UserDefaults.standard.set(leftOut.sorted(), forKey: Keys.leftOut)
        now()
    }

    /// 书文件: each book's own file goes into the folder too, so a device that has only heard of a
    /// book gets it. On by default.
    private(set) var syncsFiles = UserDefaults.standard.object(forKey: Keys.files) as? Bool ?? true

    func syncFiles(_ on: Bool) {
        syncsFiles = on
        UserDefaults.standard.set(on, forKey: Keys.files)
        now()
    }

    /// 允许使用移动网络: when on, book files (and podcast clips) also auto-sync over cellular on iOS.
    private(set) var syncsFilesOnCellular = UserDefaults.standard.bool(forKey: Keys.filesCellular)

    func syncFilesOnCellular(_ on: Bool) {
        syncsFilesOnCellular = on
        UserDefaults.standard.set(on, forKey: Keys.filesCellular)
        if on && syncsFiles { now() }
    }

    /// 有声书录音: the recordings made into 听读书 here, whole (hundreds of MB each). Off by
    /// default: where each sentence is goes with 进度和书签 anyway, so a device that brings in
    /// its own copy of the recording listens straight away.
    private(set) var syncsRecordings = UserDefaults.standard.bool(forKey: Keys.recordings)

    func syncRecordings(_ on: Bool) {
        syncsRecordings = on
        UserDefaults.standard.set(on, forKey: Keys.recordings)
        now()
    }

    /// Big files go on the phone only over Wi-Fi (unless `syncsFilesOnCellular` is on for books).
    private var bigFilesNow: Bool {
        #if os(iOS)
        let path = network.currentPath
        return path.status == .satisfied && !path.isExpensive && !path.usesInterfaceType(.cellular)
        #else
        return true
        #endif
    }

    var isOnCellular: Bool {
        #if os(iOS)
        let path = network.currentPath
        return path.status == .satisfied && (path.isExpensive || path.usesInterfaceType(.cellular))
        #else
        return false
        #endif
    }

    var needsCellularConfirm: Bool {
        Self.shouldConfirmCellularDownload(allowCellular: syncsFilesOnCellular, onCellular: isOnCellular)
    }

    nonisolated static func shouldSyncBookFiles(syncsFiles: Bool, allowCellular: Bool, onWifi: Bool) -> Bool {
        syncsFiles && (onWifi || allowCellular)
    }

    nonisolated static func shouldSyncRecordings(syncsRecordings: Bool, onWifi: Bool) -> Bool {
        syncsRecordings && onWifi
    }

    nonisolated static func shouldConfirmCellularDownload(allowCellular: Bool, onCellular: Bool) -> Bool {
        !allowCellular && onCellular
    }

    nonisolated static func remoteBookFileName(bookID: String, isMarkdown: Bool, in remoteNames: Set<String>) -> String? {
        if isMarkdown {
            return remoteNames.first(where: { $0.hasPrefix(bookID + ".mdbook.") })
                ?? remoteNames.first(where: { $0.hasPrefix(bookID + ".book.") })
        }
        return remoteNames.first(where: { $0.hasPrefix(bookID + ".book.") })
    }

    nonisolated static func localBookFileName(title: String, remoteName: String, isMarkdown: Bool) -> String {
        let rawExt = (remoteName as NSString).pathExtension
        let ext = isMarkdown && rawExt.lowercased() != "md" && rawExt.lowercased() != "markdown" ? "md" : rawExt
        let base = fileName(title)
        return ext.isEmpty ? base : "\(base).\(ext)"
    }

    private func cancelBookDownloads() {
        for task in bookDownloadTasks.values { task.cancel() }
        bookDownloadTasks.removeAll()
        downloadingBooks.removeAll()
    }

    /// What the book files would take in the folder.
    func filesSize() -> Int64 {
        Self.computeFilesSize(core: core)
    }

    func filesSizeAsync() async -> Int64 {
        await Self.computeFilesSizeAsync(core: core)
    }

    @concurrent nonisolated private static func computeFilesSizeAsync(core: YuyueCore) async -> Int64 {
        computeFilesSize(core: core)
    }

    nonisolated private static func computeFilesSize(core: YuyueCore) -> Int64 {
        let compute: () -> Int64 = {
            let books = ((try? core.books()) ?? []).filter(\.available).compactMap { try? core.originalFile(bookId: $0.id) }
            let fm = FileManager.default
            return books.reduce(0) { $0 + ((try? fm.attributesOfItem(atPath: $1)[.size] as? Int64) ?? 0) }
        }
        #if os(macOS)
        return LinkedSourceAccess.withAllAccess(compute)
        #else
        return compute()
        #endif
    }

    /// What the 听读书 made here would take in the folder.
    func recordingsSize() -> Int64 {
        let audio = Audiobooks.shared.map { a in a.all.filter { $0.book != nil && $0.made != nil }.map { a.folder($0.id) } } ?? []
        return Self.computeRecordingsSize(dirs: audio)
    }

    func recordingsSizeAsync() async -> Int64 {
        let audio = Audiobooks.shared.map { a in a.all.filter { $0.book != nil && $0.made != nil }.map { a.folder($0.id) } } ?? []
        return await Self.computeRecordingsSizeAsync(dirs: audio)
    }

    @concurrent nonisolated private static func computeRecordingsSizeAsync(dirs: [URL]) async -> Int64 {
        computeRecordingsSize(dirs: dirs)
    }

    nonisolated private static func computeRecordingsSize(dirs: [URL]) -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        for dir in dirs {
            for name in (try? fm.contentsOfDirectory(atPath: dir.path(percentEncoded: false))) ?? [] where !name.hasPrefix("emissions-") {
                total += (try? fm.attributesOfItem(atPath: dir.appending(path: name).path(percentEncoded: false))[.size] as? Int64) ?? 0
            }
        }
        return total
    }

    nonisolated private static func name(_ part: SyncPart) -> String {
        switch part {
        case .reading: "reading"
        case .notes: "notes"
        case .settings: "settings"
        }
    }

    func loadDevices() {
        devices = (try? core.devices()) ?? []
    }

    private var targetKey: String {
        switch method {
        case .webdav:
            guard let a = webdav else { return "" }
            return "webdav|\(a.url.absoluteString)|\(a.user)|\(a.folder)"
        case .s3:
            guard let a = s3 else { return "" }
            return "s3|\(a.endpoint)|\(a.bucket)|\(a.prefix)|\(a.region)|\(a.addressing)"
        case .icloud:
            return "icloud|\(Self.chosenFolder?.standardizedFileURL.path(percentEncoded: false) ?? "")"
        case .googleDrive:
            return "gdrive|\(googleEmail ?? "")"
        case .oneDrive:
            return "onedrive|\(oneDriveEmail ?? "")"
        case .none:
            return ""
        }
    }

    func hasPendingLocalChanges() -> Bool {
        guard isOn else { return false }
        let names = Set(UserDefaults.standard.stringArray(forKey: Keys.leftOut) ?? [])
        guard let version = try? core.syncVersion() else { return false }
        let key = version + "|" + names.sorted().joined(separator: ",")
        return UserDefaults.standard.string(forKey: "sync.written") != key
    }

    /// Pulls peer changes when returning to the app; throttled unless local changes are waiting.
    func onForeground() {
        guard isOn, running == nil else { return }
        if Self.shouldRunForegroundSync(now: Date(), lastSynced: lastSynced, dirty: false) || hasPendingLocalChanges() {
            now(force: false)
        }
    }

    /// Uploads local changes immediately when leaving a book or losing focus / backgrounding.
    func pushIfDirty() {
        guard isOn, hasPendingLocalChanges() else { return }
        now(force: false)
    }

    #if os(iOS)
    @ObservationIgnored private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        let id = backgroundTaskID
        backgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    /// Uploads local changes when moving to the background, holding a short UIKit background task.
    func pushIfDirtyInBackground() {
        guard isOn else { return }
        guard state == .syncing || hasPendingLocalChanges() else { return }
        if running == nil {
            now(force: false)
        }
        guard let active = running else { return }
        endBackgroundTask()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "YuyueSyncPush") { [weak self] in
            active.cancel()
            Task { @MainActor [weak self] in
                self?.endBackgroundTask()
            }
        }
        guard backgroundTaskID != .invalid else { return }
        Task { [weak self] in
            await active.value
            self?.endBackgroundTask()
        }
    }
    #endif

    #if os(macOS)
    /// Best-effort bounded flush before macOS termination so recent reading progress reaches the sync folder.
    func flushBeforeExit(timeout: Duration = Sync.exitFlushTimeout) async {
        guard isOn else { return }
        guard running != nil || hasPendingLocalChanges() else { return }
        if running == nil {
            now(force: false)
        }
        guard let active = running else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await active.value }
            group.addTask { try? await Task.sleep(for: timeout) }
            await group.next()
            group.cancelAll()
        }
    }
    #endif

    /// Exchanges changes now, queueing one follow-up round if an exchange is already under way.
    func now(force: Bool = false) {
        if running != nil {
            pendingSync = true
            if force { pendingForce = true }
            return
        }
        guard folder != nil else { return }
        let core = core
        var nextForce = force
        running = Task {
            defer {
                pendingSync = false
                pendingForce = false
                running = nil
            }
            while !Task.isCancelled {
                guard let folder = self.folder else { break }
                let runForce = nextForce
                let key = self.targetKey
                let needsPrepare = runForce || self.preparedTargetKey != key
                let onWifi = self.bigFilesNow
                let audio = Self.shouldSyncRecordings(syncsRecordings: self.syncsRecordings, onWifi: onWifi) ? Audiobooks.shared?.dir : nil
                let books = Self.shouldSyncBookFiles(syncsFiles: self.syncsFiles, allowCellular: self.syncsFilesOnCellular, onWifi: onWifi)

                state = .syncing
                needsReauth = false
                do {
                    let (exchangeApplied, files) = try await Self.exchange(core: core, folder: folder, force: runForce, prepare: needsPrepare)
                    var applied = exchangeApplied
                    if !key.isEmpty { self.preparedTargetKey = key }
                    // Book files when they're on, and 播客's episodes always; reuse the single listing snapshot.
                    let (gotBooks, notGot, gotAudio) = await Self.exchangeFiles(
                        core: core,
                        folder: folder,
                        files: files,
                        books: books,
                        audiobooks: audio
                    )
                    applied += gotBooks
                    let missed = notGot
                    if gotAudio { Audiobooks.shared?.reload() }
                    lastSynced = Date()
                    UserDefaults.standard.set(lastSynced, forKey: Keys.last)
                    // Notes and progress went across; a book file that didn't come down isn't 已同步.
                    state = missed > 0 ? .failed(String(localized: "有 \(missed) 本书的文件未下载完成，将在下次同步时重试")) : .idle
                    if applied > 0 {
                        CaptionEngine.shared.reloadSettings()
                        changed?()
                    }
                } catch is CancellationError {
                    state = .idle
                } catch {
                    self.preparedTargetKey = nil
                    if let syncError = error as? SyncError {
                        switch syncError {
                        case .signedOut, .oneDriveSignedOut:
                            needsReauth = true
                        default:
                            break
                        }
                    }
                    state = .failed(Self.message(for: error))
                }
                loadDevices()

                if pendingSync && isOn && !Task.isCancelled {
                    nextForce = pendingForce
                    pendingSync = false
                    pendingForce = false
                } else {
                    break
                }
            }
        }
    }

    /// Downloads one unavailable synced book on demand over the active network (Wi-Fi or cellular).
    func downloadBook(_ book: BookSummary) async -> BookDownloadResult {
        guard let folder else { return .notConfigured }
        guard !downloadingBooks.contains(book.id) else { return .alreadyDownloading }
        downloadingBooks.insert(book.id)
        let core = core
        let task = Task { @MainActor () -> BookDownloadResult in
            defer {
                downloadingBooks.remove(book.id)
                bookDownloadTasks.removeValue(forKey: book.id)
            }
            do {
                let outcome = try await Self.downloadBookFromFolder(book: book, folder: folder) { path in
                    _ = try await Library.importBook(core, path: path)
                }
                if outcome == .downloaded {
                    changed?()
                }
                return outcome
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failed(Self.message(for: error))
            }
        }
        bookDownloadTasks[book.id] = task
        return await task.value
    }

    @concurrent nonisolated static func downloadBookFromFolder(
        book: BookSummary,
        folder: any SyncFolder,
        importBook: @Sendable (String) async throws -> Void
    ) async throws -> BookDownloadResult {
        let isMd = book.format == .markdown
        var files = try await folder.list()
        var remoteName = remoteBookFileName(bookID: book.id, isMarkdown: isMd, in: Set(files.keys))
        if remoteName == nil, let local = folder as? LocalFolder,
           let pendingName = await local.startUbiquitousBookDownload(bookID: book.id, isMarkdown: isMd) {
            for _ in 0 ..< 30 {
                try await Task.sleep(for: .milliseconds(500))
                files = try await folder.list()
                if files[pendingName] != nil {
                    remoteName = pendingName
                    break
                }
            }
            if remoteName == nil {
                return .downloadingInICloud
            }
        }
        guard let remoteName else { return .notFoundOnRemote }
        try Task.checkCancellation()
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appending(path: "yuyue-sync-book-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let url = temp.appending(path: localBookFileName(title: book.title, remoteName: remoteName, isMarkdown: isMd))
        try await folder.download(remoteName, to: url)
        try Task.checkCancellation()
        try await importBook(url.path(percentEncoded: false))
        return .downloaded
    }

    /// Low-frequency foreground safety-net sync (caller runs this only while the app is active).
    func keepUp() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.keepUpInterval)
            guard !Task.isCancelled else { break }
            #if os(macOS)
            guard NSApp.isActive else { continue }
            #endif
            onForeground()
        }
    }

    // MARK: Where

    private var folder: (any SyncFolder)? {
        switch method {
        case .webdav: webdav.map(WebDAVFolder.init)
        case .s3: s3.map(S3Folder.init)
        case .icloud: Self.chosenFolder.map(LocalFolder.init)
        case .googleDrive: Keychain.read(Self.googleRefreshKey) != nil && GoogleAuth.clientID != nil ? GoogleDriveFolder() : nil
        case .oneDrive: Keychain.read(Self.oneDriveRefreshKey) != nil && OneDriveAuth.clientID != nil ? OneDriveFolder() : nil
        case .none: nil
        }
    }

    /// The Google account signed in for 同步, to show.
    var googleEmail: String? { UserDefaults.standard.string(forKey: Keys.googleEmail) }

    /// Signs in to Google in the system's sheet, checks the hidden folder can be reached, then
    /// syncs with it.
    func connectGoogle(authenticate: (URL, String) async throws -> URL) async throws {
        let refresh = try await GoogleAuth.signIn(authenticate: authenticate)
        Keychain.write(Self.googleRefreshKey, refresh)
        let folder = GoogleDriveFolder()
        do {
            _ = try await folder.list()
        } catch {
            Keychain.delete(Self.googleRefreshKey)
            DriveSession.shared.forget()
            throw error
        }
        UserDefaults.standard.set(await folder.email(), forKey: Keys.googleEmail)
        running?.cancel()
        running = nil
        cancelBookDownloads()
        resetRemoteCache()
        method = .googleDrive
        needsReauth = false
        targetRevision &+= 1
        now()
    }

    nonisolated static let googleRefreshKey = "sync.google.refresh"
    nonisolated static let oneDriveRefreshKey = "sync.onedrive.refresh"

    /// The Microsoft account signed in for OneDrive 同步, to show.
    var oneDriveEmail: String? { UserDefaults.standard.string(forKey: Keys.oneDriveEmail) }

    /// Signs in to OneDrive in the system's sheet, verifies the app folder (`special/approot`), then syncs.
    func connectOneDrive(authenticate: (URL, String) async throws -> URL) async throws {
        let refresh = try await OneDriveAuth.signIn(authenticate: authenticate)
        Keychain.write(Self.oneDriveRefreshKey, refresh)
        let folder = OneDriveFolder()
        do {
            try await folder.prepare()
            _ = try await folder.list()
        } catch {
            Keychain.delete(Self.oneDriveRefreshKey)
            OneDriveSession.shared.forget()
            throw error
        }
        UserDefaults.standard.set(await folder.email(), forKey: Keys.oneDriveEmail)
        running?.cancel()
        running = nil
        cancelBookDownloads()
        resetRemoteCache()
        method = .oneDrive
        needsReauth = false
        targetRevision &+= 1
        now()
    }

    nonisolated struct WebDAVAccount: Equatable, Sendable {
        var url: URL
        var user: String
        var password: String
        /// The folder on the share the devices meet in.
        var folder = "yuyue"
        var trustedCertSha256 = ""
        var trustedCertHost = ""

        var pinnedCert: PinnedCert? {
            PinnedTLS.pinnedCert(hostPort: trustedCertHost, sha256: trustedCertSha256)
        }
    }

    var webdav: WebDAVAccount? {
        _ = targetRevision
        let d = UserDefaults.standard
        guard let s = d.string(forKey: Keys.webdavURL), let url = URL(string: s) else { return nil }
        return WebDAVAccount(
            url: url,
            user: d.string(forKey: Keys.webdavUser) ?? "",
            password: Keychain.read(Keys.webdavPassword) ?? "",
            folder: d.string(forKey: Keys.webdavFolder) ?? "yuyue",
            trustedCertSha256: d.string(forKey: Keys.webdavCertSha256) ?? "",
            trustedCertHost: d.string(forKey: Keys.webdavCertHost) ?? ""
        )
    }

    /// Checks the account can be reached and listed, then keeps it.
    func connect(_ account: WebDAVAccount) async throws {
        let dav = WebDAVFolder(account)
        try await dav.prepare()
        _ = try await dav.list()
        keep(account)
    }

    /// Keeps an account 连接检查 has passed, and syncs with it.
    func keep(_ account: WebDAVAccount) {
        let normalizedURL = WebDAVFolder.normalizeBase(account.url)
        let hostPort = PinnedTLS.canonicalHostPort(normalizedURL)
        let validPin = account.pinnedCert.flatMap { pin -> PinnedCert? in
            guard normalizedURL.scheme?.lowercased() == "https",
                  let hostPort,
                  pin.hostPort.lowercased() == hostPort.lowercased() else { return nil }
            return pin
        }
        let normalized = WebDAVAccount(
            url: normalizedURL,
            user: account.user,
            password: account.password,
            folder: account.folder,
            trustedCertSha256: validPin?.sha256 ?? "",
            trustedCertHost: validPin?.hostPort ?? ""
        )
        let previous = webdav
        let targetChanged = method != .webdav
            || previous.map { WebDAVFolder.normalizeBase($0.url) != normalized.url || $0.user != normalized.user || $0.folder != normalized.folder } ?? true
        UserDefaults.standard.set(normalized.url.absoluteString, forKey: Keys.webdavURL)
        UserDefaults.standard.set(normalized.user, forKey: Keys.webdavUser)
        UserDefaults.standard.set(normalized.folder, forKey: Keys.webdavFolder)
        UserDefaults.standard.set(normalized.trustedCertSha256, forKey: Keys.webdavCertSha256)
        UserDefaults.standard.set(normalized.trustedCertHost, forKey: Keys.webdavCertHost)
        Keychain.write(Keys.webdavPassword, normalized.password)
        if targetChanged {
            running?.cancel()
            running = nil
            cancelBookDownloads()
            resetRemoteCache()
        }
        method = .webdav
        targetRevision &+= 1
        now()
    }

    nonisolated struct S3Account: Equatable, Sendable {
        var endpoint: String
        var bucket: String
        var accessKeyID: String
        var secretAccessKey: String
        var region = ""
        /// Prefix inside the bucket where devices meet.
        var prefix = "yuyue"
        var addressing: S3Addressing = .auto
        /// Optional custom `User-Agent` header (e.g. `MyClient/1.0`); empty uses default.
        var userAgent = ""

        var coreConfig: S3Config {
            S3Config(
                endpoint: endpoint,
                bucket: bucket,
                accessKeyId: accessKeyID,
                secretAccessKey: secretAccessKey,
                region: region,
                prefix: prefix,
                addressing: addressing,
                userAgent: userAgent
            )
        }
    }

    var s3: S3Account? {
        _ = targetRevision
        let d = UserDefaults.standard
        guard let endpoint = d.string(forKey: Keys.s3Endpoint), !endpoint.isEmpty,
              let bucket = d.string(forKey: Keys.s3Bucket), !bucket.isEmpty else { return nil }
        return S3Account(
            endpoint: endpoint,
            bucket: bucket,
            accessKeyID: d.string(forKey: Keys.s3AccessKeyID) ?? "",
            secretAccessKey: Keychain.read(Keys.s3SecretAccessKey) ?? "",
            region: d.string(forKey: Keys.s3Region) ?? "",
            prefix: d.string(forKey: Keys.s3Prefix) ?? "yuyue",
            addressing: Self.s3Addressing(from: d.string(forKey: Keys.s3Addressing)),
            userAgent: d.string(forKey: Keys.s3UserAgent) ?? ""
        )
    }

    /// Checks the S3 bucket can be listed and written, then keeps it.
    func connect(_ account: S3Account) async throws {
        try await S3Folder(account).prepare()
        keep(account)
    }

    /// Keeps an S3 account 连接检查 has passed, and syncs with it.
    func keep(_ account: S3Account) {
        let resolved = try? s3ResolveEndpoint(config: account.coreConfig)
        let normalized = S3Account(
            endpoint: resolved?.endpoint ?? account.endpoint.trimmingCharacters(in: .whitespacesAndNewlines),
            bucket: account.bucket.trimmingCharacters(in: .whitespacesAndNewlines),
            accessKeyID: account.accessKeyID.trimmingCharacters(in: .whitespacesAndNewlines),
            secretAccessKey: account.secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines),
            region: account.region.trimmingCharacters(in: .whitespacesAndNewlines),
            prefix: resolved?.prefix ?? account.prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/ \t\n\r")),
            addressing: account.addressing,
            userAgent: account.userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let previous = s3
        let targetChanged = method != .s3
            || previous.map {
                $0.endpoint != normalized.endpoint
                    || $0.bucket != normalized.bucket
                    || $0.prefix != normalized.prefix
                    || $0.region != normalized.region
                    || $0.addressing != normalized.addressing
            } ?? true
        let d = UserDefaults.standard
        d.set(normalized.endpoint, forKey: Keys.s3Endpoint)
        d.set(normalized.bucket, forKey: Keys.s3Bucket)
        d.set(normalized.accessKeyID, forKey: Keys.s3AccessKeyID)
        d.set(normalized.region, forKey: Keys.s3Region)
        d.set(normalized.prefix, forKey: Keys.s3Prefix)
        d.set(Self.s3AddressingKey(normalized.addressing), forKey: Keys.s3Addressing)
        d.set(normalized.userAgent, forKey: Keys.s3UserAgent)
        Keychain.write(Keys.s3SecretAccessKey, normalized.secretAccessKey)
        if targetChanged {
            running?.cancel()
            running = nil
            cancelBookDownloads()
            resetRemoteCache()
        }
        method = .s3
        targetRevision &+= 1
        now()
    }

    nonisolated static func s3AddressingKey(_ addressing: S3Addressing) -> String {
        switch addressing {
        case .auto: "auto"
        case .path: "path"
        case .virtualHosted: "virtual"
        }
    }

    nonisolated static func s3Addressing(from raw: String?) -> S3Addressing {
        switch raw {
        case "path": .path
        case "virtual": .virtualHosted
        default: .auto
        }
    }

    private static var cachedFolderBookmark: (data: Data, url: URL?)?

    /// The iCloud Drive folder picked for 同步 (a security-scoped bookmark: the app is sandboxed).
    static var chosenFolder: URL? {
        #if DEBUG
        // `-debugSyncDir <dir>`: a folder in the app's own container, to try a round between two scratch libraries.
        if let dir = UserDefaults.standard.string(forKey: "debugSyncDir") { return URL(filePath: dir, directoryHint: .isDirectory) }
        #endif
        guard let data = UserDefaults.standard.data(forKey: Keys.folder) else {
            cachedFolderBookmark = nil
            return nil
        }
        if let cached = cachedFolderBookmark, cached.data == data {
            return cached.url
        }
        var stale = false
        #if os(macOS)
        let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale)
        #else
        let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale)
        #endif
        cachedFolderBookmark = (data, url)
        return url
    }

    func choose(folder url: URL) throws {
        let previousFolder = Self.chosenFolder?.standardizedFileURL
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        let data = try url.bookmarkData(options: .withSecurityScope)
        #else
        let data = try DocumentPicker.makeFolderBookmark(for: url)
        #endif
        let targetChanged = method != .icloud || previousFolder != url.standardizedFileURL
        UserDefaults.standard.set(data, forKey: Keys.folder)
        Self.cachedFolderBookmark = nil
        guard Self.chosenFolder != nil else {
            UserDefaults.standard.removeObject(forKey: Keys.folder)
            Self.cachedFolderBookmark = nil
            throw SyncError.noFolder
        }
        if targetChanged {
            running?.cancel()
            running = nil
            cancelBookDownloads()
            resetRemoteCache()
        }
        method = .icloud
        targetRevision &+= 1
        now()
    }

    func stop() {
        running?.cancel()
        running = nil
        pendingSync = false
        pendingForce = false
        preparedTargetKey = nil
        cancelBookDownloads()
        if method == .googleDrive {
            // 停止同步 signs out too; the files stay in the Drive for the other devices.
            Keychain.delete(Self.googleRefreshKey)
            UserDefaults.standard.removeObject(forKey: Keys.googleEmail)
            DriveSession.shared.forget()
        } else if method == .oneDrive {
            Keychain.delete(Self.oneDriveRefreshKey)
            UserDefaults.standard.removeObject(forKey: Keys.oneDriveEmail)
            OneDriveSession.shared.forget()
        }
        method = .none
        state = .idle
        needsReauth = false
        targetRevision &+= 1
    }

    /// Clears cached remote file tags and write stamps when switching sync backend or folder.
    private func resetRemoteCache() {
        preparedTargetKey = nil
        let d = UserDefaults.standard
        for key in ["sync.seen", "sync.written", "sync.leftOut.done",
                    "sync.companion.seen", "sync.companion.sent",
                    "sync.audio.seen", "sync.audio.sent"] {
            d.removeObject(forKey: key)
        }
    }

    private enum Keys {
        static let method = "sync.method"
        static let last = "sync.last"
        static let webdavURL = "sync.webdav.url"
        static let webdavUser = "sync.webdav.user"
        static let webdavPassword = "sync.webdav.password"
        static let webdavFolder = "sync.webdav.folder"
        static let webdavCertSha256 = "sync.webdav.certSha256"
        static let webdavCertHost = "sync.webdav.certHost"
        static let s3Endpoint = "sync.s3.endpoint"
        static let s3Bucket = "sync.s3.bucket"
        static let s3AccessKeyID = "sync.s3.accessKeyId"
        static let s3SecretAccessKey = "sync.s3.secretAccessKey"
        static let s3Region = "sync.s3.region"
        static let s3Prefix = "sync.s3.prefix"
        static let s3Addressing = "sync.s3.addressing"
        static let s3UserAgent = "sync.s3.userAgent"
        static let folder = "sync.folder"
        static let googleEmail = "sync.google.email"
        static let oneDriveEmail = "sync.onedrive.email"
        static let leftOut = "sync.leftOut"
        static let files = "sync.files"
        static let filesCellular = "sync.files.cellular"
        static let recordings = "sync.recordings"
    }

    // MARK: Exchanging

    nonisolated private static let suffix = ".yuyue-sync.json"

    /// Reads every other device's file that changed since last time, then writes this device's
    /// own when it knows something new. Returns applied count and the single remote listing snapshot
    /// reused by book/podcast/companion/audiobook exchanges in the same sync round.
    @concurrent nonisolated private static func exchange(
        core: YuyueCore,
        folder: any SyncFolder,
        force: Bool = false,
        prepare: Bool = true
    ) async throws -> (UInt32, [String: String]) {
        if prepare {
            try await folder.prepare()
        }
        let mine = core.deviceId() + suffix
        let files = try await folder.list()
        // 同步这些 as it is now, and as it was the last time round.
        let names = Set(UserDefaults.standard.stringArray(forKey: "sync.leftOut") ?? [])
        let leftOut = [SyncPart.reading, .notes, .settings].filter { names.contains(name($0)) }
        let before = UserDefaults.standard.stringArray(forKey: "sync.leftOut.done").map(Set.init)
        // A part on again: what was passed over in files already read is only in them, so read them all.
        let reread = before.map { !$0.isSubset(of: names) } ?? false
        var seen = reread ? [:] : UserDefaults.standard.dictionary(forKey: "sync.seen") as? [String: String] ?? [:]
        var applied: UInt32 = 0
        for (name, tag) in files where name.hasSuffix(suffix) && name != mine && (force || seen[name] != tag) {
            try Task.checkCancellation()
            let data = try await folder.read(name)
            applied += try core.importChangesExcept(batch: String(decoding: data, as: UTF8.self), leftOut: leftOut)
            seen[name] = tag
        }
        UserDefaults.standard.set(seen, forKey: "sync.seen")
        let version = try core.syncVersion() + "|" + names.sorted().joined(separator: ",")
        if files[mine] == nil || UserDefaults.standard.string(forKey: "sync.written") != version {
            let everything = try core.exportChangesExcept(version: "{}", leftOut: leftOut)
            try await folder.write(mine, Data(everything.utf8))
            UserDefaults.standard.set(version, forKey: "sync.written")
        }
        UserDefaults.standard.set(names.sorted(), forKey: "sync.leftOut.done")
        return (applied, files)
    }

    /// 书文件和有声书. A book's file is `<id>.book.<ext>`: ids are the file's hash, so the same file
    /// imported anywhere is the same book. A 听读书 is `<id>.audio.<file>` for each of its files,
    /// with `info.json` written last, so a device takes it only once all of it is there. One file
    /// failing doesn't stop the rest; it's tried again next time. Returns the books taken, and
    /// whether any 听读书 came.
    @concurrent nonisolated private static func exchangeFiles(
        core: YuyueCore,
        folder: any SyncFolder,
        files: [String: String],
        books all: Bool,
        audiobooks: URL?
    ) async -> (UInt32, Int, Bool) {
        let fm = FileManager.default
        // 书文件 off (or the phone not on Wi-Fi): only 播客's episodes, a few KB each.
        let books = ((try? core.books()) ?? []).filter { all || $0.format == .podcast }
        var took: UInt32 = 0
        var missed = 0
        // Up: each book here the folder doesn't have yet. Markdown uses `.mdbook.md` so older
        // clients without native Markdown support never mis-download and import it as TXT.
        for book in books where book.available {
            let prefix = book.format == .markdown ? book.id + ".mdbook." : book.id + ".book."
            guard !files.keys.contains(where: { $0.hasPrefix(prefix) }),
                  !Task.isCancelled else { continue }
            #if os(macOS)
            LinkedSourceAccess.ensureActive(forBookID: book.id)
            #endif
            guard let path = try? core.originalFile(bookId: book.id) else { continue }
            let url = URL(filePath: path)
            let ext = book.format == .markdown ? "md" : url.pathExtension
            try? await folder.upload("\(prefix)\(ext)", from: url)
        }
        // Down: each book known here only from another device.
        let temp = fm.temporaryDirectory.appending(path: "yuyue-sync-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        for book in books where !book.available {
            let isMd = book.format == .markdown
            let name = remoteBookFileName(bookID: book.id, isMarkdown: isMd, in: Set(files.keys))
            guard !Task.isCancelled, let name else { continue }
            // Named as the book is, so a TXT/Markdown title (taken from its file name) comes out the same.
            let url = temp.appending(path: localBookFileName(title: book.title, remoteName: name, isMarkdown: isMd))
            do {
                try await folder.download(name, to: url)
                _ = try await Library.importBook(core, path: url.path(percentEncoded: false))
                took += 1
            } catch { missed += 1 }
            try? fm.removeItem(at: url)
        }
        took += await exchangePodcastFiles(core: core, folder: folder, files: files, includeClips: all)
        took += await exchangeCompanionCaches(core: core, folder: folder, files: files)
        guard let audiobooks else { return (took, missed, false) }
        return (took, missed, await exchangeAudiobooks(folder: folder, files: files, dir: audiobooks))
    }

    /// 书伴问答与前情提要纯文本缓存 (`companion/<id>.json` / `<id>.recap.json`)，一处付费多端复用.
    @concurrent nonisolated private static func exchangeCompanionCaches(
        core: YuyueCore,
        folder: any SyncFolder,
        files: [String: String]
    ) async -> UInt32 {
        let leftOut = Set(UserDefaults.standard.stringArray(forKey: "sync.leftOut") ?? [])
        guard !leftOut.contains("reading") else { return 0 }
        let fm = FileManager.default
        let dataDir = URL(filePath: core.podcastClipsDir()).deletingLastPathComponent().deletingLastPathComponent()
        let compDir = dataDir.appending(path: "companion", directoryHint: .isDirectory)
        try? fm.createDirectory(at: compDir, withIntermediateDirectories: true)

        var seen = UserDefaults.standard.dictionary(forKey: "sync.companion.seen") as? [String: String] ?? [:]
        var sent = UserDefaults.standard.dictionary(forKey: "sync.companion.sent") as? [String: String] ?? [:]
        defer {
            UserDefaults.standard.set(seen, forKey: "sync.companion.seen")
            UserDefaults.standard.set(sent, forKey: "sync.companion.sent")
        }

        func stamp(_ url: URL) -> String? {
            guard let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
            return "\(v.contentModificationDate?.timeIntervalSince1970 ?? 0)-\(v.fileSize ?? 0)"
        }

        func remoteName(for localFile: String) -> String? {
            if localFile.hasSuffix(".recap.json") {
                let id = String(localFile.dropLast(".recap.json".count))
                return id.isEmpty ? nil : "\(id).recap.json"
            }
            if localFile.hasSuffix(".json") {
                let id = String(localFile.dropLast(".json".count))
                return id.isEmpty ? nil : "\(id).companion.json"
            }
            return nil
        }

        func localName(for remote: String) -> String? {
            if remote.hasSuffix(".recap.json") {
                let id = String(remote.dropLast(".recap.json".count))
                guard !id.isEmpty, !id.contains("/"), !id.contains("..") else { return nil }
                return "\(id).recap.json"
            }
            if remote.hasSuffix(".companion.json") {
                let id = String(remote.dropLast(".companion.json".count))
                guard !id.isEmpty, !id.contains("/"), !id.contains("..") else { return nil }
                return "\(id).json"
            }
            return nil
        }

        var took: UInt32 = 0
        // Down: merge remote JSON keys into local cache so neither device clobbers the other.
        for (remote, tag) in files where seen[remote] != tag {
            guard !Task.isCancelled, let local = localName(for: remote) else { continue }
            guard let data = try? await folder.read(remote),
                  let remoteObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            let dest = compDir.appending(path: local)
            var merged = ((try? Data(contentsOf: dest)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
            var added = false
            for (k, v) in remoteObj where merged[k] == nil {
                merged[k] = v
                added = true
            }
            if added || !fm.fileExists(atPath: dest.path(percentEncoded: false)),
               let encoded = try? JSONSerialization.data(withJSONObject: merged) {
                try? encoded.write(to: dest, options: .atomic)
                took += 1
            }
            seen[remote] = tag
        }

        // Up: upload local caches created or updated since last sync.
        let locals = (try? fm.contentsOfDirectory(atPath: compDir.path(percentEncoded: false))) ?? []
        for file in locals where file.hasSuffix(".json") && !file.hasPrefix(".") {
            guard !Task.isCancelled, let remote = remoteName(for: file) else { continue }
            let url = compDir.appending(path: file)
            guard let s = stamp(url), sent[remote] != s || files[remote] == nil else { continue }
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                try? await folder.write(remote, data)
                sent[remote] = s
            }
        }
        return took
    }

    /// 播客的逐字稿 / 书房电台剧本 (`issues/<id>.json`) 与原声摘录切片 (`clips/<file>`).
    @concurrent nonisolated private static func exchangePodcastFiles(
        core: YuyueCore,
        folder: any SyncFolder,
        files: [String: String],
        includeClips: Bool
    ) async -> UInt32 {
        let fm = FileManager.default
        let leftOut = Set(UserDefaults.standard.stringArray(forKey: "sync.leftOut") ?? [])
        let hubDir = URL(filePath: core.podcastClipsDir()).deletingLastPathComponent()
        var took: UInt32 = 0

        if !leftOut.contains("reading") {
            let issuesDir = hubDir.appending(path: "issues", directoryHint: .isDirectory)
            try? fm.createDirectory(at: issuesDir, withIntermediateDirectories: true)
            let localIssues = (try? fm.contentsOfDirectory(atPath: issuesDir.path(percentEncoded: false))) ?? []
            for file in localIssues where file.hasSuffix(".json") && !file.hasPrefix(".") {
                guard !Task.isCancelled else { break }
                let id = String(file.dropLast(".json".count))
                let remote = "\(id).pod-issue.json"
                guard files[remote] == nil else { continue }
                if let data = try? Data(contentsOf: issuesDir.appending(path: file)) {
                    try? await folder.write(remote, data)
                }
            }
            for name in files.keys where name.hasSuffix(".pod-issue.json") {
                guard !Task.isCancelled else { break }
                let id = String(name.dropLast(".pod-issue.json".count))
                guard !id.isEmpty, !id.contains("/"), !id.contains("..") else { continue }
                let dest = issuesDir.appending(path: "\(id).json")
                guard !fm.fileExists(atPath: dest.path(percentEncoded: false)) else { continue }
                if let data = try? await folder.read(name) {
                    try? data.write(to: dest, options: .atomic)
                    took += 1
                }
            }
        }

        if includeClips && !leftOut.contains("notes") {
            let clipsDir = hubDir.appending(path: "clips", directoryHint: .isDirectory)
            try? fm.createDirectory(at: clipsDir, withIntermediateDirectories: true)
            let localClips = (try? fm.contentsOfDirectory(atPath: clipsDir.path(percentEncoded: false))) ?? []
            for file in localClips where !file.hasPrefix(".") {
                guard !Task.isCancelled else { break }
                let remote = "\(file).pod-clip"
                guard files[remote] == nil else { continue }
                try? await folder.upload(remote, from: clipsDir.appending(path: file))
            }
            for name in files.keys where name.hasSuffix(".pod-clip") {
                guard !Task.isCancelled else { break }
                let file = String(name.dropLast(".pod-clip".count))
                guard !file.isEmpty, !file.hasPrefix("."), !file.contains("/"), !file.contains("..") else { continue }
                let dest = clipsDir.appending(path: file)
                guard !fm.fileExists(atPath: dest.path(percentEncoded: false)) else { continue }
                let partial = clipsDir.appending(path: ".\(file).download")
                if (try? await folder.download(name, to: partial)) != nil {
                    _ = try? fm.replaceItemAt(dest, withItemAt: partial)
                    took += 1
                } else {
                    try? fm.removeItem(at: partial)
                }
            }
        }
        return took
    }

    @concurrent nonisolated private static func exchangeAudiobooks(folder: any SyncFolder, files: [String: String], dir: URL) async -> Bool {
        let fm = FileManager.default
        func info(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
        func parts(_ info: [String: Any]) -> [String] { (info["files"] as? [String] ?? []) + ["cover.jpg", "timings.json"] }
        func stamp(_ url: URL) -> String? {
            guard let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
            return "\(v.contentModificationDate?.timeIntervalSince1970 ?? 0)-\(v.fileSize ?? 0)"
        }
        // What was last put up from here, by file, so 微调 goes up again.
        var sent = UserDefaults.standard.dictionary(forKey: "sync.audio.sent") as? [String: String] ?? [:]
        var seen = UserDefaults.standard.dictionary(forKey: "sync.audio.seen") as? [String: String] ?? [:]
        defer {
            UserDefaults.standard.set(sent, forKey: "sync.audio.sent")
            UserDefaults.standard.set(seen, forKey: "sync.audio.seen")
        }
        let ids = (try? fm.contentsOfDirectory(atPath: dir.path(percentEncoded: false))) ?? []
        // Up: the 听读书 made here, laid against a book.
        for id in ids {
            let here = dir.appending(path: id, directoryHint: .isDirectory)
            guard let data = try? Data(contentsOf: here.appending(path: "info.json")), let i = info(data),
                  i["book"] is String, i["made"] != nil else { continue }
            var whole = true
            for part in parts(i) + ["info.json"] {
                let url = here.appending(path: part)
                guard !Task.isCancelled, let now = stamp(url) else { continue }
                let name = "\(id).audio.\(part)"
                // info.json last, and only once the rest is up.
                if part == "info.json", !whole { break }
                // New to the folder, or changed since it went up (微调). What came from another
                // device was marked sent when it came.
                guard files[name] == nil || sent[name].map({ $0 != now }) == true else { continue }
                do {
                    try await folder.upload(name, from: url)
                    sent[name] = now
                } catch { whole = false }
            }
        }
        // Down: one from another device, once its info.json is there.
        var got = false
        for (name, tag) in files where name.hasSuffix(".audio.info.json") && seen[name] != tag {
            guard !Task.isCancelled, let data = try? await folder.read(name), let i = info(data) else { continue }
            let id = String(name.dropLast(".audio.info.json".count))
            guard !id.isEmpty, !id.contains("/") else { continue }
            let here = dir.appending(path: id, directoryHint: .isDirectory)
            try? fm.createDirectory(at: here, withIntermediateDirectories: true)
            var whole = true
            for part in parts(i) {
                let remote = "\(id).audio.\(part)"
                let url = here.appending(path: part)
                guard let remoteTag = files[remote] else { continue }
                let present = fm.fileExists(atPath: url.path(percentEncoded: false))
                // The recording doesn't change; the timings do (微调).
                if present, part != "timings.json" || seen[remote] == remoteTag {
                    if sent[remote] == nil { sent[remote] = stamp(url) }
                    continue
                }
                do {
                    let partial = here.appending(path: part + ".download")
                    try await folder.download(remote, to: partial)
                    if present, (try? Data(contentsOf: partial)) == (try? Data(contentsOf: url)) {
                        try? fm.removeItem(at: partial)
                    } else {
                        _ = try fm.replaceItemAt(url, withItemAt: partial)
                        got = true
                    }
                    sent[remote] = stamp(url)
                    seen[remote] = remoteTag
                } catch { whole = false }
            }
            guard whole else { continue }
            let url = here.appending(path: "info.json")
            if (try? Data(contentsOf: url)) != data {
                try? data.write(to: url, options: .atomic)
                got = true
            }
            sent[name] = stamp(url)
            seen[name] = tag
        }
        return got
    }

    /// A book's title as a file name.
    nonisolated private static func fileName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|").union(.controlCharacters)
        let clean = title.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let cut = String(clean.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return cut.isEmpty ? "book" : cut
    }

    static func message(for error: Error) -> String {
        switch error {
        case SyncError.status(401), SyncError.status(403), SyncError.webdavStatus(401, _, _), SyncError.webdavStatus(403, _, _):
            String(localized: "账号或密码有误")
        case SyncError.status(404), SyncError.webdavStatus(404, _, _):
            String(localized: "服务器上没有这个地址")
        case SyncError.webdavStatus(405, let method, _):
            switch method {
            case .propfind: String(localized: "这个地址不是 WebDAV 入口（HTTP 405），检查路径末尾如 /dav/")
            case .mkcol, .put: String(localized: "服务器拒绝写入（HTTP 405），检查目录路径与 WebDAV 写入权限")
            default: String(localized: "服务器拒绝此操作（HTTP 405），检查 WebDAV 路径与权限")
            }
        case SyncError.status(405):
            String(localized: "服务器拒绝此操作（HTTP 405），检查 WebDAV 路径与权限")
        case SyncError.status(507), SyncError.webdavStatus(507, _, _):
            String(localized: "网盘空间不足（HTTP 507）")
        case SyncError.webdavStatus(let code, _, let detail):
            if let detail, !detail.isEmpty { String(localized: "服务器返回错误（\(code)）：\(detail)") }
            else { String(localized: "服务器返回错误（\(code)），请稍后重试") }
        case SyncError.status(let code): String(localized: "服务器返回错误（\(code)），请稍后重试")
        case SyncError.s3(let status, let code, _):
            switch code {
            case "InvalidAccessKeyId", "SignatureDoesNotMatch": String(localized: "AccessKey 不正确或签名不匹配")
            case "NoSuchBucket": String(localized: "找不到这个存储桶")
            case "AccessDenied": String(localized: "没有这个存储桶的访问权限")
            case "RequestTimeTooSkewed": String(localized: "设备时间偏差过大，请校准系统时间")
            case "PermanentRedirect", "AuthorizationHeaderMalformed": String(localized: "区域或寻址方式不匹配")
            default: status == 401 || status == 403 ? String(localized: "AccessKey 无效或权限不足") : String(localized: "服务器返回错误（\(status)）")
            }
        case SyncError.drive(let status, let reason, let message):
            switch reason {
            case "storageQuotaExceeded": String(localized: "Google Drive 云端空间不足")
            case "rateLimitExceeded", "userRateLimitExceeded": String(localized: "Google Drive 请求过于频繁，请稍后重试")
            case "accessNotConfigured": String(localized: "Google Drive 服务尚未启用，请稍后重试或改用 WebDAV / S3")
            default:
                if let message, !message.isEmpty {
                    String(localized: "Google Drive 返回错误（\(status)）：\(String(message.prefix(140)))")
                } else {
                    String(localized: "Google Drive 返回错误（\(status)）")
                }
            }
        case SyncError.oneDrive(let apiError):
            switch apiError.kind {
            case .signedOut: String(localized: "OneDrive 账号授权已失效，请重新登录")
            case .quotaExceeded: String(localized: "OneDrive 云端空间不足")
            case .rateLimited: String(localized: "OneDrive 请求过于频繁，请稍后重试")
            case .accessDenied: String(localized: "没有 OneDrive 应用目录的访问权限，请重新登录")
            case .notFound: String(localized: "OneDrive 中找不到该同步文件")
            case .conflict: String(localized: "OneDrive 文件冲突，将在下次同步时重试")
            case .other:
                if !apiError.message.isEmpty {
                    String(localized: "OneDrive 返回错误（\(apiError.status)）：\(String(apiError.message.prefix(140)))")
                } else {
                    String(localized: "OneDrive 返回错误（\(apiError.status)）")
                }
            }
        case SyncError.noFolder: String(localized: "未找到同步文件夹，请重新选择")
        case SyncError.signedOut: String(localized: "Google 账号授权已失效，请重新登录")
        case SyncError.signInFailed: String(localized: "Google 登录未通过，请重试")
        case SyncError.notRegistered: String(localized: "当前版本暂未支持 Google Drive 同步")
        case SyncError.oneDriveSignedOut: String(localized: "OneDrive 账号授权已失效，请重新登录")
        case SyncError.oneDriveSignInFailed: String(localized: "OneDrive 登录未通过，请重试")
        case SyncError.oneDriveNotRegistered: String(localized: "当前版本暂未支持 OneDrive 同步")
        case let e as ASWebAuthenticationSessionError where e.code == .canceledLogin: String(localized: "已取消登录")
        case is CancellationError: String(localized: "已取消登录")
        case let e as URLError where e.code == .appTransportSecurityRequiresSecureConnection:
            String(localized: "公网 http:// 受系统安全限制，局域网可用 http://，公网请用 https://")
        case let e as URLError where WebDAVCheck.certificateCodes.contains(e.code):
            String(localized: "服务器证书不受信任，请点击「立即检查」核对证书指纹")
        case let e as URLError where e.code == .notConnectedToInternet: String(localized: "当前未连接网络")
        case let e as URLError where e.code == .timedOut: String(localized: "连接超时")
        case let e as URLError where e.code == .cannotFindHost || e.code == .cannotConnectToHost: String(localized: "无法连接服务器")
        default: Library.message(for: error)
        }
    }
}

nonisolated enum SyncError: Error {
    case status(Int)
    case webdavStatus(Int, method: WebDAVMethod, detail: String?)
    case s3(status: Int, code: String?, message: String?)
    case drive(status: Int, reason: String?, message: String?)
    case oneDrive(OneDriveApiError)
    case noFolder
    /// Google took the sign-in back, or it ran out.
    case signedOut
    case signInFailed
    /// No Google client id in this build.
    case notRegistered
    /// OneDrive token revoked or expired.
    case oneDriveSignedOut
    case oneDriveSignInFailed
    /// No OneDrive Entra client id in this build.
    case oneDriveNotRegistered
}

/// A folder the devices meet in: file name → a tag that changes when the file does.
nonisolated protocol SyncFolder: Sendable {
    func prepare() async throws
    func list() async throws -> [String: String]
    func read(_ name: String) async throws -> Data
    func write(_ name: String, _ data: Data) async throws
    /// 书文件 and recordings, without holding them in memory.
    func upload(_ name: String, from file: URL) async throws
    func download(_ name: String, to file: URL) async throws
}

nonisolated extension SyncFolder {
    /// The sync files are JSON; everything else goes as it is.
    static func type(of name: String) -> String {
        name.hasSuffix(".json") ? "application/json" : "application/octet-stream"
    }

    /// Puts a file downloaded to `temp` at `file`.
    static func place(_ temp: URL, at file: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: file.path(percentEncoded: false)) { try fm.removeItem(at: file) }
        try fm.moveItem(at: temp, to: file)
    }
}

// MARK: - WebDAV

/// 坚果云、群晖、Nextcloud…: files under `<base>/yuyue/`.
nonisolated struct WebDAVFolder: SyncFolder {
    let base: URL
    let user: String
    let password: String
    var folder = "yuyue"
    let pinnedCert: PinnedCert?

    init(_ account: Sync.WebDAVAccount) {
        base = account.url
        user = account.user
        password = account.password
        folder = account.folder
        pinnedCert = account.pinnedCert
    }

    private func trustDelegate() -> TrustPeek? {
        pinnedCert.map { TrustPeek(pinned: $0) }
    }

    /// Guarantees a trailing slash on a WebDAV base URL so collection requests don't hit 301 redirects that drop auth.
    static func normalizeBase(_ url: URL) -> URL {
        guard !url.absoluteString.hasSuffix("/") else { return url }
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        let path = comps.percentEncodedPath
        comps.percentEncodedPath = path.isEmpty ? "/" : path + "/"
        return comps.url ?? url
    }

    var normalizedBase: URL { Self.normalizeBase(base) }

    var folderSegments: [String] {
        folder.split(separator: "/").map(String.init).filter { !$0.isEmpty }
    }

    var dir: URL {
        folderSegments.reduce(normalizedBase) { current, seg in
            current.appending(path: seg, directoryHint: .isDirectory)
        }
    }

    func prepare() async throws {
        let segments = folderSegments
        guard !segments.isEmpty else { return }
        var current = normalizedBase
        let delegate = trustDelegate()
        for (index, seg) in segments.enumerated() {
            current = current.appending(path: seg, directoryHint: .isDirectory)
            var r = request(current, "MKCOL")
            r.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: r, delegate: delegate)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 405: collection already exists (or path rejects MKCOL, caught by subsequent PROPFIND/PUT).
            if (200 ..< 300).contains(code) || code == 405 { continue }
            // Read-only parent mounts may answer 301/403 even when the parent already exists; let the final segment decide.
            let isLast = index == segments.count - 1
            if !isLast && (code == 301 || code == 403) { continue }
            throw SyncError.webdavStatus(code, method: .mkcol, detail: PinnedTLS.extractServerDetail(data, response: response))
        }
    }

    func list() async throws -> [String: String] {
        var r = request(dir, "PROPFIND")
        r.setValue("1", forHTTPHeaderField: "Depth")
        r.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getetag/><d:getlastmodified/><d:getcontentlength/></d:prop></d:propfind>
        """.utf8)
        let data = try await send(r, method: .propfind)
        return PropfindParser.parse(data, baseDir: dir)
    }

    func read(_ name: String) async throws -> Data {
        try await send(request(dir.appending(path: name, directoryHint: .notDirectory), "GET"), method: .get)
    }

    func write(_ name: String, _ data: Data) async throws {
        var r = request(dir.appending(path: name, directoryHint: .notDirectory), "PUT")
        r.setValue(Self.type(of: name), forHTTPHeaderField: "Content-Type")
        r.httpBody = data
        _ = try await send(r, method: .put)
    }

    func upload(_ name: String, from file: URL) async throws {
        var r = request(dir.appending(path: name, directoryHint: .notDirectory), "PUT")
        r.setValue(Self.type(of: name), forHTTPHeaderField: "Content-Type")
        r.timeoutInterval = 600
        let (data, response) = try await URLSession.shared.upload(for: r, fromFile: file, delegate: trustDelegate())
        try Self.check(response, method: .put, data: data)
    }

    func download(_ name: String, to file: URL) async throws {
        var r = request(dir.appending(path: name, directoryHint: .notDirectory), "GET")
        r.timeoutInterval = 600
        let (temp, response) = try await URLSession.shared.download(for: r, delegate: trustDelegate())
        try Self.check(response, method: .get, data: nil)
        try Self.place(temp, at: file)
    }

    private static func check(_ response: URLResponse, method: WebDAVMethod, data: Data?) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(code) else {
            let detail = data.flatMap { PinnedTLS.extractServerDetail($0, response: response) }
            throw SyncError.webdavStatus(code, method: method, detail: detail)
        }
    }

    func request(_ url: URL, _ method: String) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        r.httpMethod = method
        if !user.isEmpty {
            let token = Data("\(user):\(password)".utf8).base64EncodedString()
            r.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        return r
    }

    private func send(_ r: URLRequest, method: WebDAVMethod) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: r, delegate: trustDelegate())
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(code) else {
            throw SyncError.webdavStatus(code, method: method, detail: PinnedTLS.extractServerDetail(data, response: response))
        }
        return data
    }
}

/// The file names and tags in a PROPFIND answer.
private nonisolated final class PropfindParser: NSObject, XMLParserDelegate {
    private let baseDir: URL
    private let basePath: String
    private var out: [String: String] = [:]
    private var href = ""
    private var tag = ""
    private var modified = ""
    private var length = ""
    private var isCollection = false
    private var text = ""

    private init(baseDir: URL) {
        self.baseDir = baseDir
        self.basePath = Self.normalizedPath(baseDir.path(percentEncoded: false))
    }

    static func parse(_ data: Data, baseDir: URL) -> [String: String] {
        let p = PropfindParser(baseDir: baseDir)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = p
        parser.parse()
        return p.out
    }

    private static func normalizedPath(_ raw: String) -> String {
        "/" + raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func resolvedPath(for rawHref: String) -> String {
        let url = URL(string: rawHref, relativeTo: baseDir)
            ?? rawHref.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.union(CharacterSet(charactersIn: "%")))
                .flatMap { URL(string: $0, relativeTo: baseDir) }
        let decoded = url?.path(percentEncoded: false) ?? (rawHref.removingPercentEncoding ?? rawHref)
        return Self.normalizedPath(decoded)
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        if name == "response" {
            href = ""
            tag = ""
            modified = ""
            length = ""
            isCollection = false
        } else if name == "collection" {
            isCollection = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "href": href = value
        case "getetag": tag = value
        case "getlastmodified": modified = value
        case "getcontentlength": length = value
        case "response":
            guard !isCollection, !href.isEmpty, !href.hasSuffix("/") else { return }
            let itemPath = resolvedPath(for: href)
            guard itemPath != basePath else { return }
            let file = itemPath.split(separator: "/").last.map(String.init) ?? ""
            if !file.isEmpty {
                out[file] = "\(tag)|\(modified)|\(length)"
            }
        default: break
        }
    }
}

// MARK: - A folder on disk (iCloud Drive)

nonisolated struct LocalFolder: SyncFolder {
    let url: URL

    @concurrent func prepare() async throws {
        try scoped {
            let path = url.path(percentEncoded: false)
            if FileManager.default.fileExists(atPath: path) { return }
            var coordErr: NSError?
            var exists = false
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordErr) { coordinated in
                exists = FileManager.default.fileExists(atPath: coordinated.path(percentEncoded: false))
            }
            guard exists else { throw SyncError.noFolder }
        }
    }

    @concurrent func list() async throws -> [String: String] {
        try scoped {
            let names = try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))
            var out: [String: String] = [:]
            for name in names {
                // iCloud keeps files not yet downloaded as ".name.icloud".
                if name.hasPrefix("."), name.hasSuffix(".icloud") {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: url.appending(path: name))
                    continue
                }
                let v = try? url.appending(path: name).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                out[name] = "\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)-\(v?.fileSize ?? 0)"
            }
            return out
        }
    }

    @concurrent func startUbiquitousBookDownload(bookID: String, isMarkdown: Bool) async -> String? {
        (try? scoped {
            let names = try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))
            let stubNames = names.compactMap { raw -> (stub: String, real: String)? in
                guard raw.hasPrefix("."), raw.hasSuffix(".icloud") else { return nil }
                let real = String(raw.dropFirst().dropLast(".icloud".count))
                return (raw, real)
            }
            guard let target = Sync.remoteBookFileName(bookID: bookID, isMarkdown: isMarkdown, in: Set(stubNames.map(\.real))),
                  let match = stubNames.first(where: { $0.real == target }) else { return nil }
            try? FileManager.default.startDownloadingUbiquitousItem(at: url.appending(path: match.stub))
            return match.real
        }) ?? nil
    }

    @concurrent func read(_ name: String) async throws -> Data {
        try scoped { try Data(contentsOf: url.appending(path: name)) }
    }

    @concurrent func write(_ name: String, _ data: Data) async throws {
        try scoped { try data.write(to: url.appending(path: name), options: .atomic) }
    }

    func upload(_ name: String, from file: URL) async throws {
        try await Self.copy(file, to: url.appending(path: name), scope: url)
    }

    func download(_ name: String, to file: URL) async throws {
        try await Self.copy(url.appending(path: name), to: file, scope: url)
    }

    /// Off the main thread: a book can be big.
    @concurrent nonisolated private static func copy(_ from: URL, to: URL, scope: URL) async throws {
        let on = scope.startAccessingSecurityScopedResource()
        defer { if on { scope.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let temp = to.deletingLastPathComponent().appending(path: ".\(to.lastPathComponent).\(UUID().uuidString)")
        try fm.copyItem(at: from, to: temp)
        try place(temp, at: to)
    }

    private func scoped<T>(_ body: () throws -> T) throws -> T {
        let on = url.startAccessingSecurityScopedResource()
        defer { if on { url.stopAccessingSecurityScopedResource() } }
        return try body()
    }
}

// MARK: - Keychain

#if os(macOS)
/// The Mac keeps keys in a file in the app's container. Its keychain ties an item to the app's code
/// signature, and without a Developer ID the signature changes with every build, so each update
/// would ask for the login password once per key. The file is plain text, readable only by this
/// user, and outside the library so it's never in a snapshot or a sync.
nonisolated enum Keychain {
    private static let store = Mutex<[String: String]?>(nil)

    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Yuyue/secrets.json")
    }

    /// `-debugNoKeychain 1`: a scratch run neither sees the real keys nor changes them.
    private static var off: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "debugNoKeychain")
        #else
        false
        #endif
    }

    private static func loadFromDisk() -> [String: String] {
        guard let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return decoded
    }

    private static func save(_ secrets: [String: String]) {
        guard let data = try? JSONEncoder().encode(secrets) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: file, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func read(_ key: String) -> String? {
        if off { return nil }
        return store.withLock { cached in
            if let cached { return cached[key] }
            let loaded = loadFromDisk()
            cached = loaded
            return loaded[key]
        }
    }

    static func write(_ key: String, _ value: String) {
        if off { return }
        store.withLock { cached in
            var secrets = cached ?? loadFromDisk()
            secrets[key] = value
            cached = secrets
            save(secrets)
        }
    }

    static func delete(_ key: String) {
        if off { return }
        store.withLock { cached in
            var secrets = cached ?? loadFromDisk()
            guard secrets.removeValue(forKey: key) != nil else {
                cached = secrets
                return
            }
            cached = secrets
            save(secrets)
        }
    }
}
#else
nonisolated enum Keychain {
    private static let service = "app.yuyue.Yuyue"
    /// In-memory cache (storing both hits and `errSecItemNotFound` misses) so SwiftUI render
    /// passes never storm synchronous `SecItemCopyMatching` IPC on the main thread.
    private static let cache = Mutex<[String: String?]>([:])

    static func read(_ key: String) -> String? {
        if let hit = cache.withLock({ $0[key] }) { return hit }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: key, kSecReturnData as String: true]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        let value: String? = (status == errSecSuccess) ? (item as? Data).map { String(decoding: $0, as: UTF8.self) } : nil
        if status == errSecSuccess || status == errSecItemNotFound {
            cache.withLock { $0[key] = value }
        }
        return value
    }

    static func write(_ key: String, _ value: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = Data(value.utf8)
        let status = SecItemAdd(add as CFDictionary, nil)
        cache.withLock { store in
            if status == errSecSuccess {
                store[key] = value
            } else {
                store.removeValue(forKey: key)
            }
        }
    }

    static func delete(_ key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        cache.withLock { $0[key] = .some(nil) }
    }
}
#endif
