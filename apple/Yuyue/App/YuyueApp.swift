import SwiftUI

@main
struct YuyueApp: App {
    @State private var library: Result<Library, Error>
    #if os(macOS)
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    #else
    @UIApplicationDelegateAdaptor private var delegate: ReaderOrientationDelegate
    #endif

    init() {
        AirTraffic.start()
        if !Feedback.appKey.isEmpty {
            AirCrashReports.start(apiKey: Feedback.appKey, endpoint: Feedback.crashEndpoint, teamID: Feedback.teamID)
        }
        let loaded = Result { try Library() }
        _library = State(initialValue: loaded)
        #if os(macOS)
        if case .success(let lib) = loaded {
            AppDelegate.library = lib
        }
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        // The shelf and each book get their own windows.
        Window(String(localized: "书架"), id: "library") {
            root
        }
        .defaultSize(width: 1040, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("从文件导入…") {
                    MacMenuBar.openWindow?(id: "library")
                    NotificationCenter.default.post(name: .importLocalFiles, object: nil)
                }
                .keyboardShortcut("o")
                Button("关联原文件…") {
                    MacMenuBar.openWindow?(id: "library")
                    NotificationCenter.default.post(name: .linkLocalFiles, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command, .option])
                Button("远程书库…") {
                    MacMenuBar.openWindow?(id: "library")
                    NotificationCenter.default.post(name: .openRemoteLibrary, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }
            ReaderCommands()
            FeedbackCommands()
            UpdateCommands()
        }

        WindowGroup(String(localized: "读书"), id: "reader", for: String.self) { $bookID in
            if let bookID, case .success(let library) = library {
                // A window given another book starts over, rather than keep the last one's state.
                ReaderScreen(library: library, bookID: bookID)
                    .id(bookID)
                    .environment(library)
                    .environment(\.switchBook) { $bookID.wrappedValue = $0 }
            }
        }
        // A landscape window, the column in the middle and room for the notes beside it.
        .defaultSize(width: 1040, height: 720)
        // 58 high: the standard bar, not the compact one.
        .windowToolbarStyle(.unified(showsTitle: true))

        Settings {
            if case .success(let library) = library {
                MacSettings(library: library)
                    .environment(library)
            }
        }
        .defaultSize(width: 1020, height: 640)
        .windowResizability(.automatic)
        #else
        WindowGroup {
            root
        }
        #endif
    }

    @ViewBuilder private var root: some View {
        switch library {
        case .success(let library):
            #if os(macOS)
            MacShelfView(library: library)
                .environment(library)
            #else
            PhoneRoot(library: library)
                .environment(library)
                .background(YYColor.bg.ignoresSafeArea())
                .overlay { LanguageSweepOnce() }
                .task {
                    #if DEBUG
                    DebugShots.run()
                    #endif
                }
            #endif
        case .failure(let error):
            ContentUnavailableView("无法打开书库", systemImage: "exclamationmark.triangle", description: Text(Library.message(for: error)))
        }
    }
}

#if os(macOS)
/// Files opened with 语阅 from 访达 (or dropped on its icon). SwiftUI's `onOpenURL` hears only the
/// first of several opened together; this hears them all.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Opened before the shelf was there to take them.
    @MainActor static var waiting: [URL] = []
    /// True once the app begins terminating (`⌘Q`), so closing reader windows keeps `mac.lastBook`.
    @MainActor static var isTerminating = false
    /// Shared library reference for flushing dirty sync state before quitting.
    @MainActor static weak var library: Library?

    /// Started by macOS as a login item (开机时打开语阅): no window, only the menu bar.
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { AppAppearance.apply() }
        #if DEBUG
        DebugShots.run()
        #endif
        guard LoginItem.launchedAtLogin else { return }
        DispatchQueue.main.async {
            for w in NSApp.windows where w.identifier?.rawValue.hasPrefix("library") == true { w.close() }
        }
    }

    /// Closing the shelf leaves 语阅 running (the menu bar, a show's time to be written).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon when every window is closed brings the shelf back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            MainActor.assumeIsolated { MacMenuBar.openWindow?(id: "library") }
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            Self.waiting += urls
            let shelfVisible = application.windows.contains { $0.isVisible && $0.identifier?.rawValue.hasPrefix("library") == true }
            if !shelfVisible { MacMenuBar.openWindow?(id: "library") }
            NotificationCenter.default.post(name: .filesOpened, object: nil)
        }
    }

    /// Ends any open sheets and flushes dirty sync changes briefly so `NSApp.terminate` neither
    /// stalls on a modal session nor drops the user's latest reading progress.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let shouldWait = MainActor.assumeIsolated { () -> Bool in
            Self.isTerminating = true
            for window in sender.windows {
                for sheet in window.sheets { window.endSheet(sheet) }
            }
            guard let library = Self.library else { return false }
            library.flushOpenReadingProgress()
            guard library.sync.isOn,
                  library.sync.state == .syncing || library.sync.hasPendingLocalChanges() else {
                return false
            }
            Task { @MainActor in
                await library.sync.flushBeforeExit()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return true
        }
        return shouldWait ? .terminateLater : .terminateNow
    }
}

extension Notification.Name {
    static let filesOpened = Notification.Name("yuyue.filesOpened")
    /// An episode's ‹ 播客: the shelf window opens on 播客, not on 全部.
    static let showPodcasts = Notification.Name("yuyue.showPodcasts")
    static let importLocalFiles = Notification.Name("yuyue.importLocalFiles")
    static let linkLocalFiles = Notification.Name("yuyue.linkLocalFiles")
    static let openRemoteLibrary = Notification.Name("yuyue.openRemoteLibrary")
    static let showRemoteSource = Notification.Name("yuyue.showRemoteSource")
}
#endif
