import OSLog
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

/// Typed errors surfaced by the system file/folder picker so callers never silently swallow failures.
enum DocumentPickerError: LocalizedError, Equatable {
    case cannotPresent
    case emptySelection
    case folderAccessDenied

    var errorDescription: String? {
        switch self {
        case .cannotPresent:
            String(localized: "无法打开系统文件选择器，请重试")
        case .emptySelection:
            String(localized: "未获取到所选文件，请重试")
        case .folderAccessDenied:
            String(localized: "无法获得该文件夹的访问权限，请重新选择或换用其他目录")
        }
    }
}

/// Cross-platform file/folder picker helper.
///
/// On iOS, SwiftUI's `.fileImporter` always opens external files in-place (`asCopy: false`) and is
/// prone to silent failures or dropped callbacks across self-signed IPAs, nested navigation/sheet
/// hierarchies, and mixed `.folder` + file selections. This wrapper presents UIKit's
/// `UIDocumentPickerViewController` directly:
/// - File picking uses `asCopy: true` so iOS materializes iCloud / FileProvider items into the
///   app's temporary sandbox inbox before invoking the delegate.
/// - Folder picking uses `forOpeningContentTypes: [.folder]` with a strongly retained delegate
///   session and explicit error/empty-selection reporting.
enum DocumentPicker {
    nonisolated static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "app.yuyue.Yuyue",
        category: "DocumentPicker"
    )

    enum Mode {
        case files(contentTypes: [UTType], allowsMultipleSelection: Bool)
        case folder

        var label: String {
            switch self {
            case .files(_, let multi): multi ? "files-multi" : "files-single"
            case .folder: "folder"
            }
        }
    }

    /// Strips `.folder` (forbidden with `asCopy: true`) and deduplicates while preserving order.
    nonisolated static func sanitizedFileContentTypes(_ contentTypes: [UTType]) -> [UTType] {
        var seen: Set<UTType> = []
        var result: [UTType] = []
        for type in contentTypes where type != .folder {
            if seen.insert(type).inserted {
                result.append(type)
            }
        }
        return result.isEmpty ? [.item] : result
    }

    #if os(iOS)
    /// Builds a `UIDocumentPickerViewController` configured for either `asCopy: true` file import
    /// or security-scoped folder access.
    static func makePicker(mode: Mode) -> UIDocumentPickerViewController {
        let picker: UIDocumentPickerViewController
        switch mode {
        case .files(let contentTypes, let allowsMultipleSelection):
            picker = UIDocumentPickerViewController(
                forOpeningContentTypes: sanitizedFileContentTypes(contentTypes),
                asCopy: true
            )
            picker.allowsMultipleSelection = allowsMultipleSelection
        case .folder:
            picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
            picker.allowsMultipleSelection = false
        }
        picker.shouldShowFileExtensions = true
        return picker
    }

    /// Coordinates reading an external security-scoped URL (e.g. from `onOpenURL`, iCloud Drive,
    /// or a watched folder) so FileProvider items are materialized before native/Rust I/O reads them.
    /// URLs already inside the app's own container bypass coordination overhead.
    nonisolated static func withCoordinatedRead<T>(
        _ url: URL,
        options: NSFileCoordinator.ReadingOptions = [],
        _ body: (URL) throws -> T
    ) throws -> T {
        let home = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
            .standardizedFileURL.path(percentEncoded: false)
        let target = url.resolvingSymlinksInPath()
            .standardizedFileURL.path(percentEncoded: false)
        let homePrefix = home.hasSuffix("/") ? home : home + "/"
        if target == home || target.hasPrefix(homePrefix) {
            return try body(url)
        }
        var coordinatorError: NSError?
        var bodyResult: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: options, error: &coordinatorError) { coordinatedURL in
            bodyResult = Result { try body(coordinatedURL) }
        }
        if let coordinatorError {
            throw coordinatorError
        }
        guard let bodyResult else {
            throw DocumentPickerError.folderAccessDenied
        }
        return try bodyResult.get()
    }

    /// Creates a persistent bookmark for a user-picked folder on iOS, validating that the
    /// produced bookmark actually resolves before returning it so selection never fails silently.
    nonisolated static func makeFolderBookmark(for url: URL) throws -> Data {
        func verify(_ data: Data) -> Data? {
            var stale = false
            return (try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale)) != nil ? data : nil
        }
        // Prefer creating the bookmark directly from the picker's security-scoped URL first;
        // some iCloud Drive / third-party FileProvider folders reject coordinated minimal bookmarks.
        if let direct = try? url.bookmarkData(), let ok = verify(direct) {
            return ok
        }
        let coordinated: Data? = try? withCoordinatedRead(url, options: .withoutChanges) { coord in
            if let full = try? coord.bookmarkData(), let ok = verify(full) {
                return ok
            }
            if let min = try? coord.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ), let ok = verify(min) {
                return ok
            }
            throw DocumentPickerError.folderAccessDenied
        }
        if let coordinated {
            return coordinated
        }
        if let minimal = try? url.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ), let ok = verify(minimal) {
            return ok
        }
        throw DocumentPickerError.folderAccessDenied
    }

    /// Strongly retains the `UIDocumentPickerDelegate` for the entire lifetime of a presented
    /// picker so SwiftUI view updates cannot nil out `picker.delegate` mid-selection.
    final class ActiveSession: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        private static var active: [ObjectIdentifier: ActiveSession] = [:]

        static var activeCount: Int {
            pruneDead()
            return active.count
        }

        private weak var picker: UIDocumentPickerViewController?
        private let modeLabel: String
        private var finished = false
        private let onDismissBinding: () -> Void
        private let onPick: ([URL]) -> Void
        private let onFailure: (Error) -> Void

        init(
            picker: UIDocumentPickerViewController,
            modeLabel: String,
            onDismissBinding: @escaping () -> Void,
            onPick: @escaping ([URL]) -> Void,
            onFailure: @escaping (Error) -> Void
        ) {
            self.picker = picker
            self.modeLabel = modeLabel
            self.onDismissBinding = onDismissBinding
            self.onPick = onPick
            self.onFailure = onFailure
            super.init()
            Self.pruneDead()
            Self.active[ObjectIdentifier(picker)] = self
        }

        private static func pruneDead() {
            active = active.filter { $0.value.picker != nil }
        }

        private func releaseSession() {
            finished = true
            if let picker {
                Self.active.removeValue(forKey: ObjectIdentifier(picker))
            } else {
                Self.pruneDead()
            }
            onDismissBinding()
        }

        private func deliverAfterDismissal(of controller: UIViewController, _ action: @escaping () -> Void) {
            var delivered = false
            let deliverOnce: @MainActor () -> Void = {
                guard !delivered else { return }
                delivered = true
                action()
            }
            if let coordinator = controller.transitionCoordinator {
                let scheduled = coordinator.animate(alongsideTransition: nil) { _ in
                    Task { @MainActor in deliverOnce() }
                }
                if !scheduled {
                    deliverOnce()
                } else {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(450))
                        deliverOnce()
                    }
                }
            } else if controller.presentingViewController != nil && !controller.isBeingDismissed {
                controller.dismiss(animated: true) {
                    Task { @MainActor in deliverOnce() }
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    deliverOnce()
                }
            } else {
                deliverOnce()
            }
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard !finished else { return }
            DocumentPicker.logger.notice("UIDocumentPicker(\(self.modeLabel, privacy: .public)) picked \(urls.count, privacy: .public) item(s)")
            // Retain security-scoped access across picker dismissal so iOS does not revoke
            // FileProvider/iCloud Drive permissions before `onPick` creates bookmarks or reads files.
            let retained = urls.filter { $0.startAccessingSecurityScopedResource() }
            releaseSession()
            let onPick = onPick
            let onFailure = onFailure
            deliverAfterDismissal(of: controller) {
                defer {
                    for url in retained { url.stopAccessingSecurityScopedResource() }
                }
                if urls.isEmpty {
                    onFailure(DocumentPickerError.emptySelection)
                } else {
                    onPick(urls)
                }
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard !finished else { return }
            DocumentPicker.logger.info("UIDocumentPicker(\(self.modeLabel, privacy: .public)) cancelled")
            releaseSession()
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            guard !finished else { return }
            DocumentPicker.logger.info("UIDocumentPicker(\(self.modeLabel, privacy: .public)) dismissed interactively")
            releaseSession()
        }

        func cancelIfStillPresented() {
            guard !finished else { return }
            let current = picker
            releaseSession()
            if let current, current.presentingViewController != nil, !current.isBeingDismissed {
                current.dismiss(animated: true)
            }
        }
    }
    #endif
}

#if os(iOS)
private struct DocumentPickerPresenterHost: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let mode: DocumentPicker.Mode
    let onPick: ([URL]) -> Void
    let onFailure: (Error) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.onPick = onPick
        coordinator.onFailure = onFailure
        coordinator.mode = mode
        coordinator.dismissBinding = { [isPresented = $isPresented] in
            if isPresented.wrappedValue {
                isPresented.wrappedValue = false
            }
        }

        if isPresented {
            coordinator.presentIfNeeded(from: uiViewController)
        } else {
            coordinator.dismissIfNeeded()
        }
    }

    final class Coordinator {
        var mode: DocumentPicker.Mode = .folder
        var onPick: ([URL]) -> Void = { _ in }
        var onFailure: (Error) -> Void = { _ in }
        var dismissBinding: () -> Void = {}

        private weak var activeSession: DocumentPicker.ActiveSession?
        private var pendingTask: Task<Void, Never>?

        func presentIfNeeded(from host: UIViewController) {
            if activeSession != nil || pendingTask != nil { return }
            pendingTask = Task { @MainActor [weak self, weak host] in
                defer { self?.pendingTask = nil }
                guard let self, let host else { return }
                await self.attemptPresent(from: host, remainingAttempts: 12)
            }
        }

        func dismissIfNeeded() {
            pendingTask?.cancel()
            pendingTask = nil
            if let session = activeSession {
                activeSession = nil
                session.cancelIfStillPresented()
            }
        }

        private func attemptPresent(from host: UIViewController, remainingAttempts: Int) async {
            guard !Task.isCancelled else { return }
            let lookup = Self.activePresenter(from: host)
            if let presenter = lookup.presenter {
                let picker = DocumentPicker.makePicker(mode: mode)
                let capturedDismiss = dismissBinding
                let capturedOnPick = onPick
                let capturedOnFailure = onFailure
                let session = DocumentPicker.ActiveSession(
                    picker: picker,
                    modeLabel: mode.label,
                    onDismissBinding: { [weak self] in
                        self?.activeSession = nil
                        capturedDismiss()
                    },
                    onPick: { [weak self] urls in
                        (self?.onPick ?? capturedOnPick)(urls)
                    },
                    onFailure: { [weak self] error in
                        (self?.onFailure ?? capturedOnFailure)(error)
                    }
                )
                picker.delegate = session
                picker.presentationController?.delegate = session
                activeSession = session
                DocumentPicker.logger.notice("Presenting UIDocumentPicker(\(self.mode.label, privacy: .public)) from \(String(describing: type(of: presenter)), privacy: .public)")
                presenter.present(picker, animated: true)
                return
            }

            if remainingAttempts > 0 {
                if let transitioning = lookup.waitingForTransition,
                   let transitionCoordinator = transitioning.transitionCoordinator {
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        var resumed = false
                        let resumeOnce: @MainActor () -> Void = {
                            guard !resumed else { return }
                            resumed = true
                            continuation.resume()
                        }
                        let scheduled = transitionCoordinator.animate(alongsideTransition: nil) { _ in
                            Task { @MainActor in resumeOnce() }
                        }
                        if !scheduled {
                            resumeOnce()
                        } else {
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(450))
                                resumeOnce()
                            }
                        }
                    }
                } else {
                    try? await Task.sleep(for: .milliseconds(60))
                }
                guard !Task.isCancelled else { return }
                await attemptPresent(from: host, remainingAttempts: remainingAttempts - 1)
                return
            }

            DocumentPicker.logger.error("Failed to find presenter for UIDocumentPicker(\(self.mode.label, privacy: .public))")
            dismissBinding()
            onFailure(DocumentPickerError.cannotPresent)
        }

        private static func keyRootViewController() -> UIViewController? {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let foreground = scenes.first { $0.activationState == .foregroundActive }
                ?? scenes.first { $0.activationState == .foregroundInactive }
                ?? scenes.first
            return foreground?.windows.first(where: \.isKeyWindow)?.rootViewController
                ?? foreground?.windows.first?.rootViewController
        }

        private static func activePresenter(
            from host: UIViewController
        ) -> (presenter: UIViewController?, waitingForTransition: UIViewController?) {
            var anchor: UIViewController? = host.view.window != nil ? host : keyRootViewController()
            while let current = anchor, current.isBeingDismissed {
                anchor = current.presentingViewController
            }
            guard var current = anchor ?? keyRootViewController() else {
                return (nil, nil)
            }
            while let presented = current.presentedViewController {
                if presented.isBeingDismissed {
                    return (nil, presented)
                }
                current = presented
            }
            if current.isBeingPresented {
                return (nil, current)
            }
            return (current, nil)
        }
    }
}
#endif

extension View {
    /// Presents the system file picker. On iOS, uses `UIDocumentPickerViewController(..., asCopy: true)`
    /// directly to avoid SwiftUI `.fileImporter` silent failures and in-place sandbox issues.
    @ViewBuilder
    func yyFilePicker(
        isPresented: Binding<Bool>,
        contentTypes: [UTType],
        allowsMultipleSelection: Bool = false,
        onPick: @escaping ([URL]) -> Void,
        onFailure: @escaping (Error) -> Void = { _ in }
    ) -> some View {
        #if os(iOS)
        background {
            DocumentPickerPresenterHost(
                isPresented: isPresented,
                mode: .files(contentTypes: contentTypes, allowsMultipleSelection: allowsMultipleSelection),
                onPick: onPick,
                onFailure: onFailure
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        #else
        fileImporter(
            isPresented: isPresented,
            allowedContentTypes: contentTypes,
            allowsMultipleSelection: allowsMultipleSelection
        ) { result in
            switch result {
            case .success(let urls):
                if urls.isEmpty {
                    onFailure(DocumentPickerError.emptySelection)
                } else {
                    onPick(urls)
                }
            case .failure(let error):
                DocumentPicker.logger.error("macOS fileImporter failed: \(error.localizedDescription, privacy: .public)")
                onFailure(error)
            }
        }
        #endif
    }

    /// Single-file convenience overload of `yyFilePicker`.
    @ViewBuilder
    func yyFilePicker(
        isPresented: Binding<Bool>,
        contentTypes: [UTType],
        onPick: @escaping (URL) -> Void,
        onFailure: @escaping (Error) -> Void = { _ in }
    ) -> some View {
        yyFilePicker(
            isPresented: isPresented,
            contentTypes: contentTypes,
            allowsMultipleSelection: false,
            onPick: { urls in
                if let first = urls.first {
                    onPick(first)
                } else {
                    onFailure(DocumentPickerError.emptySelection)
                }
            },
            onFailure: onFailure
        )
    }

    /// Presents the system folder picker. On iOS, uses `UIDocumentPickerViewController(forOpeningContentTypes: [.folder])`
    /// directly with a strongly retained delegate session and explicit failure reporting.
    @ViewBuilder
    func yyFolderPicker(
        isPresented: Binding<Bool>,
        onPick: @escaping (URL) -> Void,
        onFailure: @escaping (Error) -> Void = { _ in }
    ) -> some View {
        #if os(iOS)
        background {
            DocumentPickerPresenterHost(
                isPresented: isPresented,
                mode: .folder,
                onPick: { urls in
                    if let first = urls.first {
                        onPick(first)
                    } else {
                        onFailure(DocumentPickerError.emptySelection)
                    }
                },
                onFailure: onFailure
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        #else
        fileImporter(
            isPresented: isPresented,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let first = urls.first {
                    onPick(first)
                } else {
                    onFailure(DocumentPickerError.emptySelection)
                }
            case .failure(let error):
                DocumentPicker.logger.error("macOS folder fileImporter failed: \(error.localizedDescription, privacy: .public)")
                onFailure(error)
            }
        }
        #endif
    }
}
