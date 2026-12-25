#if os(macOS)
import SwiftUI
import Sparkle

/// Background staging & installation on the Mac: `UpdateCenter` checks `update.json` once a day
/// and surfaces the floating capsule; Sparkle silently downloads, verifies the EdDSA signature, and
/// stages the installer in the background (`automaticallyDownloadsUpdates = true`) so quitting
/// applies it automatically and clicking 「现在重启」 relaunches immediately without extra popups.
///
/// `-YYUpdateBase http://localhost:8000/` points it at a folder of one's own (a draft release
/// served from `dist/`), to try an update before it's published.
@MainActor
final class Updates: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static let shared = Updates()

    private(set) var controller: SPUStandardUpdaterController!
    private var immediateInstall: (() -> Void)?

    private override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        controller.updater.automaticallyChecksForUpdates = false
        controller.updater.automaticallyDownloadsUpdates = true
    }

    #if arch(x86_64)
    nonisolated private static let appcast = "appcast-x86_64.xml"
    #else
    nonisolated private static let appcast = "appcast.xml"
    #endif

    /// Silently checks the appcast and downloads/extracts the update in the background so it is
    /// ready to install on quit or on immediate relaunch.
    func stageInBackground() {
        guard immediateInstall == nil else { return }
        guard !controller.updater.sessionInProgress else { return }
        controller.updater.checkForUpdatesInBackground()
    }

    /// Applies the staged update immediately when ready; otherwise falls back to Sparkle's
    /// interactive download flow.
    func installNow() {
        if let run = immediateInstall {
            run()
            return
        }
        controller.checkForUpdates(nil)
    }

    func check() { installNow() }

    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        // The folder `UpdateCenter` found on its channel, so Sparkle installs the version it showed.
        let d = UserDefaults.standard
        #if DEBUG
        if let own = d.string(forKey: "YYUpdateBase") {
            return (own.hasSuffix("/") ? own : own + "/") + Self.appcast
        }
        #endif
        let fallback = ModelDownload.prefersChinaMirror ? UpdateCenter.mirrorLatest : UpdateCenter.latest
        let base = d.string(forKey: "update.feedBase") ?? fallback
        return base + Self.appcast
    }

    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool {
        false
    }

    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        immediateInstall = immediateInstallHandler
        UpdateCenter.shared.markStaged(version: item.displayVersionString)
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        // Keep `immediateInstall` intact while an update is staged; Sparkle will install it on quit
        // or when the user clicks 「现在重启」.
    }

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        // Our own floating capsule presents scheduled updates; never pop an unsolicited Sparkle modal.
        false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        // Handled by UpdateCenter's floating capsule.
    }
}

/// 语阅 → 检查更新…, under 关于语阅.
struct UpdateCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("检查更新…") { UpdateCenter.shared.checkFromMenu() }
        }
    }
}
#endif
