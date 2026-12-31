import AVFoundation
import Foundation
import Observation
import SwiftUI
import YuyueCore

/// 跨端超轻量中英双语离线神经朗读模型（`米粒 mili-tts` v0.3.1，Apache-2.0，纯 Rust 引擎）。
///
/// - 总下载体积约 8.5 MB（5.07 MB Q8 双语主干 + 3 × 126 KiB FiLM 音色适配器 + 3.00 MB `mili-yomi-zh` 多音字与停顿模型）；
/// - 峰值内存约 78 MB，全端所有设备均可离线流畅运行；
/// - 三个音色（苏晴、林溪、陆川）均原生支持中文、英文及中英混排，并在内存中瞬时热切；
/// - 下载链路优先尝试魔搭（ModelScope）国内源 / GitHub Releases 单包归档，未同步或失败时自动回退至
///   `hf-mirror.com` / `huggingface.co` 与上游 GitHub Release 逐文件断点续传，全链路核对 SHA-256 摘要。
nonisolated enum MiliModel {
    static let ready = Notification.Name("yuyue.miliReady")

    static let folderName = "mili-tts-0_3_1"
    static let archiveName = "mili-tts-0_3_1.zip"
    static let totalMegabytesLabel = "8.5 MB"
    static let hfBase = "https://huggingface.co/kevinzhow/mili-tts/resolve/v0.3.1/"
    static let upstreamReleaseBase = "https://github.com/kevinzhow/mili-tts/releases/download/"

    /// Peak RSS is ~78 MiB, so Mili runs cleanly on all supported macOS and iOS devices.
    static let deviceUnsupported = false

    static func folder(_ dataDir: URL) -> URL {
        Aligner.folder(dataDir).appending(path: folderName, directoryHint: .isDirectory)
    }

    static func installed(_ dataDir: URL) -> Bool {
        miliBundleInstalled(dir: folder(dataDir).path(percentEncoded: false))
    }

    static var isInstalled: Bool {
        guard let ctx = LiveVoiceModel.context else { return false }
        return installed(ctx.dataDir)
    }

    static var isReadyToSpeak: Bool {
        isInstalled
    }

    static func supportsLanguage(_ tag: String) -> Bool {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return miliSupportsLanguage(raw: trimmed)
    }

    static func allSpeakers() -> [MiliVoiceSpec] {
        miliBuiltinVoices()
    }

    static func builtinVoices(for language: String) -> [MiliVoice] {
        guard supportsLanguage(language) else { return [] }
        return allSpeakers().map(MiliVoice.init(spec:))
    }

    static func defaultNarrator(for language: String) -> MiliVoice? {
        guard isInstalled, supportsLanguage(language) else { return nil }
        let list = builtinVoices(for: language)
        return list.first(where: { $0.spec.narrator }) ?? list.first
    }

    static func find(_ id: String) -> MiliVoice? {
        guard id.hasPrefix("mili.") else { return nil }
        return allSpeakers().first(where: { $0.id == id }).map(MiliVoice.init(spec:))
    }

    /// Ensures the Mili v0.3.1 bundle is installed locally: tries fast single-zip archive first,
    /// then falls back cleanly to per-file SHA-256 verified downloads from hf-mirror / Hugging Face
    /// and upstream `kevinzhow/mili-tts` GitHub Releases.
    @concurrent
    static func ensureInstalled(
        into dataDir: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let target = folder(dataDir)
        if installed(dataDir) {
            progress(1.0)
            return
        }

        let files = miliBundleFiles()
        let totalBytes = files.reduce(Int64(0)) { $0 + Int64($1.sizeBytes) }
        let fm = FileManager.default
        try fm.createDirectory(at: target, withIntermediateDirectories: true)

        let free = (try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        if let free, free < totalBytes + 32 * 1024 * 1024 {
            throw CocoaError(.fileWriteOutOfSpace)
        }

        // 1. Optional fast path: single archive from ModelScope / GitHub Releases `models-1`.
        let partZip = Aligner.folder(dataDir).appending(path: ".\(folderName).zip.part")
        let archiveURLs = ModelDownload.candidateURLs(for: archiveName)
        var archiveSucceeded = false
        do {
            try await ModelDownload.downloadWithResume(
                urls: archiveURLs,
                to: partZip,
                expectedBytes: nil,
                expectedBlake3: nil
            ) { done, total in
                let denom = max(total, totalBytes, 1)
                progress(min(0.95, max(0, Double(done) / Double(denom) * 0.95)))
            }
            let stage = Aligner.folder(dataDir).appending(
                path: ".\(folderName)-unpack-\(UUID().uuidString)",
                directoryHint: .isDirectory
            )
            defer { try? fm.removeItem(at: stage) }
            try unpackModel(zip: partZip.path(percentEncoded: false), to: stage.path(percentEncoded: false))
            if miliBundleInstalled(dir: stage.path(percentEncoded: false)) {
                try? fm.removeItem(at: target)
                try fm.moveItem(at: stage, to: target)
                try? fm.removeItem(at: partZip)
                archiveSucceeded = true
            } else {
                try? fm.removeItem(at: partZip)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try? fm.removeItem(at: partZip)
        }

        if archiveSucceeded {
            progress(1.0)
            return
        }

        // 2. Direct per-file fallback from hf-mirror / Hugging Face and upstream GitHub Releases with SHA-256 verification.
        var completedBytes: Int64 = 0
        for file in files {
            let dst = target.appending(path: file.relPath)
            if let existingSize = ModelDownload.fileSize(dst), existingSize == Int64(file.sizeBytes) {
                completedBytes += Int64(file.sizeBytes)
            }
        }
        let denom = max(totalBytes, 1)
        if completedBytes > 0 {
            progress(min(0.99, Double(completedBytes) / Double(denom)))
        }

        for file in files {
            try Task.checkCancellation()
            let dst = target.appending(path: file.relPath)
            if let existingSize = ModelDownload.fileSize(dst), existingSize == Int64(file.sizeBytes) {
                continue
            }
            let parent = dst.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let part = parent.appending(path: ".\(dst.lastPathComponent).part")
            var urls: [URL] = []
            if let hfURL = URL(string: hfBase + file.hfPath) {
                urls.append(contentsOf: ModelDownload.huggingFaceFallbackURLs(for: hfURL))
            }
            if let ghURL = URL(string: "\(upstreamReleaseBase)\(file.githubTag)/\(file.relPath)"), !urls.contains(ghURL) {
                urls.append(ghURL)
            }
            guard !urls.isEmpty else { throw URLError(.badURL) }

            let baseDone = completedBytes
            let fileBytes = Int64(file.sizeBytes)
            try await ModelDownload.downloadWithResume(
                urls: urls,
                to: part,
                expectedBytes: fileBytes,
                expectedBlake3: "sha256:\(file.sha256)"
            ) { done, _ in
                let overall = min(denom, baseDone + min(done, fileBytes))
                progress(min(0.99, max(0, Double(overall) / Double(denom))))
            }
            try? fm.removeItem(at: dst)
            try fm.moveItem(at: part, to: dst)
            completedBytes += fileBytes
            progress(min(0.99, Double(completedBytes) / Double(denom)))
        }

        guard installed(dataDir) else {
            throw MiliModelError.incompleteDownload
        }
        progress(1.0)
    }
}

nonisolated enum MiliModelError: LocalizedError {
    case notInstalled
    case incompleteDownload

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            String(localized: "米粒离线语音包尚未下载")
        case .incompleteDownload:
            String(localized: "米粒离线语音包校验未通过，请重新下载")
        }
    }
}

/// 持有单个 `MiliEngine` 实例，串行执行中英双语合成，并支持随时取消或释放。
actor MiliEngineHost {
    static let shared = MiliEngineHost()

    private var held: (bundleDir: URL, engine: MiliEngine)?

    private func openIfNeeded(dataDir: URL) throws -> MiliEngine {
        let dir = MiliModel.folder(dataDir)
        if let held, held.bundleDir == dir {
            return held.engine
        }
        guard MiliModel.installed(dataDir) else {
            throw MiliModelError.notInstalled
        }
        held?.engine.cancel()
        held = nil
        let engine = try MiliEngine.open(bundleDir: dir.path(percentEncoded: false))
        held = (dir, engine)
        return engine
    }

    func synthesize(
        dataDir: URL,
        voiceKey: String,
        text: String,
        speedScale: Float = 1.0,
        seed: UInt32 = 0
    ) throws -> MiliAudio {
        let engine = try openIfNeeded(dataDir: dataDir)
        return try engine.synthesize(
            voiceKey: voiceKey,
            text: text,
            speedScale: speedScale,
            seed: seed
        )
    }

    func cancel() {
        held?.engine.cancel()
    }

    func close() {
        held?.engine.cancel()
        held = nil
    }
}

/// 米粒离线语音的下载与状态管理器。
@MainActor @Observable
final class MiliDownload {
    static let shared = MiliDownload()

    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case paused(Double)
        case ready
        case failed

        enum Kind: Equatable { case idle, downloading, paused, ready, failed }

        var kind: Kind {
            switch self {
            case .idle: .idle
            case .downloading: .downloading
            case .paused: .paused
            case .ready: .ready
            case .failed: .failed
            }
        }
    }

    private static let pendingVoiceKey = "mili.pendingVoice"

    private(set) var phase: Phase = .idle
    private(set) var pendingVoice: [String: String] = [:]

    var isDownloading: Bool {
        phase.kind == .downloading
    }

    @ObservationIgnored private var runID: UInt64 = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    private init() {
        if let saved = UserDefaults.standard.dictionary(forKey: Self.pendingVoiceKey) as? [String: String] {
            pendingVoice = saved
        }
        refresh()
    }

    func queueSelection(_ voiceID: String, for bookKey: String) {
        pendingVoice[bookKey] = voiceID
        UserDefaults.standard.set(pendingVoice, forKey: Self.pendingVoiceKey)
        if phase == .ready {
            applyPendingVoices()
        } else if phase == .idle || phase == .failed || phase.kind == .paused {
            start()
        }
    }

    func pendingVoiceName(for bookKey: String) -> String? {
        guard let id = pendingVoice[bookKey] else { return nil }
        return MiliModel.allSpeakers().first(where: { $0.id == id })?.name
    }

    /// Snapshots and clears queued voice selections BEFORE posting `Player.voicePreferenceChanged`
    /// to avoid synchronous re-entrancy (`LESSONS.md`).
    func applyPendingVoices() {
        guard !pendingVoice.isEmpty, let dataDir = LiveVoiceModel.context?.dataDir,
              MiliModel.installed(dataDir) else { return }
        let readyEntries = pendingVoice
        pendingVoice = [:]
        UserDefaults.standard.removeObject(forKey: Self.pendingVoiceKey)
        for (bookKey, voiceID) in readyEntries {
            let lang = bookKey.hasPrefix("player.voice.")
                ? String(bookKey.dropFirst("player.voice.".count))
                : bookKey
            Player.saveVoicePreference(voiceID, for: lang, notify: false)
        }
        NotificationCenter.default.post(name: Player.voicePreferenceChanged, object: nil)
    }

    func refresh() {
        guard let dataDir = LiveVoiceModel.context?.dataDir else {
            phase = .idle
            return
        }
        if case .downloading = phase { return }
        let installed = MiliModel.installed(dataDir)
        if case .paused = phase {
            if installed {
                phase = .ready
                applyPendingVoices()
            }
            return
        }
        phase = installed ? .ready : .idle
        if installed {
            applyPendingVoices()
        }
    }

    func start() {
        guard let ctx = LiveVoiceModel.context else { return }
        if task != nil { return }
        let dataDir = ctx.dataDir
        if MiliModel.installed(dataDir) {
            phase = .ready
            applyPendingVoices()
            return
        }
        runID &+= 1
        let currentRun = runID
        let initialFrac: Double = if case .paused(let f) = phase { f } else { 0 }
        phase = .downloading(initialFrac)
        let relay = ModelDownload.ProgressRelay { [weak self] frac in
            guard let self, self.runID == currentRun, case .downloading = self.phase else { return }
            self.phase = .downloading(frac)
        }
        task = Task { [weak self] in
            defer {
                if let self, self.runID == currentRun {
                    self.task = nil
                }
            }
            do {
                try await MiliModel.ensureInstalled(into: dataDir) { frac in
                    relay.send(frac)
                }
                guard let self, self.runID == currentRun else { return }
                let ok = MiliModel.installed(dataDir)
                self.phase = ok ? .ready : .failed
                if ok {
                    self.applyPendingVoices()
                    NotificationCenter.default.post(name: MiliModel.ready, object: nil)
                }
            } catch is CancellationError {
                guard let self, self.runID == currentRun else { return }
                if self.phase != .ready, self.phase.kind != .paused {
                    self.phase = .idle
                }
            } catch {
                guard let self, self.runID == currentRun else { return }
                self.phase = .failed
            }
        }
    }

    func pause() {
        guard case .downloading(let frac) = phase else { return }
        runID &+= 1
        task?.cancel()
        task = nil
        phase = .paused(frac)
    }

    func cancel() {
        runID &+= 1
        task?.cancel()
        task = nil
        if phase != .ready {
            phase = .idle
        }
    }

    func remove() {
        cancel()
        guard let ctx = LiveVoiceModel.context else { return }
        let dir = ctx.dataDir
        Task {
            await MiliEngineHost.shared.close()
            let modelsDir = Aligner.folder(dir)
            try? FileManager.default.removeItem(at: MiliModel.folder(dir))
            try? FileManager.default.removeItem(at: modelsDir.appending(path: ".\(MiliModel.folderName).zip.part"))
            await MainActor.run { self.refresh() }
        }
    }
}

/// 米粒（mili-tts v0.3.1）内置中英双语离线旁白语音。
nonisolated struct MiliVoice: Voice {
    let spec: MiliVoiceSpec

    var id: String { spec.id }
    var name: String { spec.name }
    var qualityName: String? { String(localized: "米粒离线") }
    var isOffline: Bool { true }
    var summaryLine: String { spec.summary }

    func speaks(_ language: String) -> Bool {
        MiliModel.supportsLanguage(language)
    }

    @concurrent func render(_ text: String, language: String) async throws -> Speech? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let ctx = LiveVoiceModel.context, MiliModel.installed(ctx.dataDir) else {
            throw MiliModelError.notInstalled
        }
        let audio = try await MiliEngineHost.shared.synthesize(
            dataDir: ctx.dataDir,
            voiceKey: spec.voiceKey,
            text: trimmed
        )
        guard !audio.samples.isEmpty else { return nil }
        return CardVoice.speech(from: audio.samples, sampleRate: Double(audio.sampleRate))
    }
}
