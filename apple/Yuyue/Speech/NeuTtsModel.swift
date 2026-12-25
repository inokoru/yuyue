import AVFoundation
import Foundation
import Observation
import SwiftUI
import Synchronization
import YuyueCore

/// 跨端超轻量 9 语离线神经旁白与本地克隆模型（`NeuTTS Mini 1`，NeuTTS Open License v1.1）。
///
/// - 基础包约 75 MB（`neutts-backbone-q8_0.gguf` + `neutts-decoder-q8_0.gguf` + 22 席多语种 `.mtv` 音色）；
/// - 支持 9 语（中/英/日/韩/法/德/西/意/葡）原生文本规范化、低延迟流式合成与词级时间戳；
/// - 可选按需扩展：本地克隆编码器（47 MB，Apache-2.0）、Apple Neural Engine 加速包（120 MB）、日文词典（107 MB，BSD-3-Clause）；
/// - 动态库 `NeuTTS.framework` 在编译期与运行时双重硬关闭遥测（`NEUTTS_TELEMETRY_DEFAULT=-1` + `options.telemetry = 0`）。
nonisolated enum NeuTtsModel {
    static let engine = "neutts-mini-1"
    static let folderName = "neutts-mini-1"

    static let baseBundleURL = URL(string: "https://github.com/inokoru/yuyue/releases/download/models-1/neutts-mini-1-base.zip")!
    static let baseBundleDigest = "sha256:a10d917bb28273dec430da2dbf6ba651587f6ef7d1a1f8b67e22781dd43911f7"
    static let baseBundleBytes: Int64 = 69_814_342
    static let totalMegabytes = 67

    static let encoderFileName = "neutts-voice-encoder-q8_0.gguf"
    static let encoderURL = URL(string: "https://github.com/inokoru/yuyue/releases/download/models-1/neutts-voice-encoder-q8_0.gguf")!
    static let encoderDigest = "sha256:716fae94ff76eabd4dca162e6b07f37f4c8b020478bf67ee84dc0b7f9a7a4f08"
    static let encoderBytes: Int64 = 49_207_712
    static let encoderMegabytes = 47

    static let aneBundleURL = URL(string: "https://github.com/inokoru/yuyue/releases/download/models-1/neutts-mini-1-ane.zip")!
    static let aneBundleDigest = "sha256:b9a7cbdcdc063249a658da5bca8edae6035ba343707c78c081738e073ca57649"
    static let aneBundleBytes: Int64 = 111_235_255
    static let aneMegabytes = 106

    static let jaBundleURL = URL(string: "https://github.com/inokoru/yuyue/releases/download/models-1/neutts-mini-1-ja.zip")!
    static let jaBundleDigest = "sha256:1a76d899cb1ca2f05ff5c418f5f06e0317a435df3db4bbf335596448ead92564"
    static let jaBundleBytes: Int64 = 23_643_018
    static let jaMegabytes = 23

    static let backboneFileName = "neutts-backbone-q8_0.gguf"
    static let decoderFileName = "neutts-decoder-q8_0.gguf"

    static let ready = Notification.Name("yuyue.neuttsReady")

    #if os(iOS)
    static let deviceUnsupported = ProcessInfo.processInfo.physicalMemory < 3_000_000_000
    #else
    static let deviceUnsupported = false
    #endif

    static var hintDir: String? { Bundle.main.privateFrameworksPath }

    static func effectiveHintDir(dataDir: URL?) -> String? {
        if let fw = Bundle.main.privateFrameworksPath {
            let bundled = (fw as NSString).appendingPathComponent("NeuTTS.framework/NeuTTS")
            if FileManager.default.fileExists(atPath: bundled) {
                return fw
            }
        }
        if let dataDir {
            let localDir = folder(dataDir)
            for candidate in ["NeuTTS.framework/NeuTTS", "libneutts.dylib"] {
                if FileManager.default.fileExists(atPath: localDir.appending(path: candidate).path(percentEncoded: false)) {
                    return localDir.path(percentEncoded: false)
                }
            }
        }
        return Bundle.main.privateFrameworksPath
    }

    static func folder(_ dataDir: URL) -> URL {
        Aligner.folder(dataDir).appending(path: folderName, directoryHint: .isDirectory)
    }

    static func backboneURL(_ dataDir: URL) -> URL {
        folder(dataDir).appending(path: backboneFileName)
    }

    static func decoderURL(_ dataDir: URL) -> URL {
        folder(dataDir).appending(path: decoderFileName)
    }

    static func encoderModelURL(_ dataDir: URL) -> URL {
        folder(dataDir).appending(path: encoderFileName)
    }

    static func voiceFileURL(for key: String, in dataDir: URL) -> URL {
        folder(dataDir).appending(path: "voices").appending(path: "\(key).mtv")
    }

    static func dataDirPath(in dataDir: URL) -> String? {
        if let fwURL = Bundle.main.privateFrameworksURL?.appending(path: "NeuTTS.framework"),
           let bundled = Bundle(url: fwURL)?.path(forResource: "neutts-data", ofType: nil) {
            return bundled
        }
        if let fw = Bundle(identifier: "com.neuphonic.NeuTTS")?.path(forResource: "neutts-data", ofType: nil) {
            return fw
        }
        let localFw = folder(dataDir).appending(path: "NeuTTS.framework")
        if let localBundled = Bundle(url: localFw)?.path(forResource: "neutts-data", ofType: nil) {
            return localBundled
        }
        let local = folder(dataDir).appending(path: "neutts-data", directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: local.path(percentEncoded: false)) {
            return local.path(percentEncoded: false)
        }
        return nil
    }

    static func installed(_ dataDir: URL) -> Bool {
        guard !deviceUnsupported else { return false }
        let fm = FileManager.default
        return fm.fileExists(atPath: backboneURL(dataDir).path(percentEncoded: false))
            && fm.fileExists(atPath: decoderURL(dataDir).path(percentEncoded: false))
    }

    static func encoderInstalled(_ dataDir: URL) -> Bool {
        guard !deviceUnsupported else { return false }
        return FileManager.default.fileExists(atPath: encoderModelURL(dataDir).path(percentEncoded: false))
    }

    static func japaneseInstalled(_ dataDir: URL) -> Bool {
        guard !deviceUnsupported else { return false }
        let dic = folder(dataDir).appending(path: "japanese").appending(path: "sys.dic")
        return FileManager.default.fileExists(atPath: dic.path(percentEncoded: false))
    }

    static func aneInstalled(_ dataDir: URL) -> Bool {
        guard !deviceUnsupported else { return false }
        let prefill = folder(dataDir).appending(path: "neutts-backbone-q8_0.prefill.mlmodelc")
        return FileManager.default.fileExists(atPath: prefill.path(percentEncoded: false))
    }

    private static let runtimeCached = Mutex<Bool?>(nil)

    static func cachedRuntimeAvailable() -> Bool? {
        guard !deviceUnsupported else { return false }
        return runtimeCached.withLock { $0 }
    }

    static func runtimeAvailable() -> Bool {
        guard !deviceUnsupported else { return false }
        if let cached = runtimeCached.withLock({ $0 }) { return cached }
        let ok = neuttsRuntimeAvailable(hintDir: effectiveHintDir(dataDir: LiveVoiceModel.context?.dataDir))
        runtimeCached.withLock { $0 = ok }
        return ok
    }

    @concurrent static func probeRuntimeAvailable() async -> Bool {
        runtimeAvailable()
    }

    static var isInstalled: Bool {
        guard let ctx = LiveVoiceModel.context else { return false }
        return installed(ctx.dataDir)
    }

    static var isReadyToSpeak: Bool {
        isInstalled && (cachedRuntimeAvailable() ?? runtimeAvailable())
    }

    static let supportedLanguages: Set<String> = Set(neuttsSupportedLanguages())

    static func supportsLanguage(_ tag: String) -> Bool {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let primary = trimmed
            .replacingOccurrences(of: "_", with: "-")
            .split(separator: "-")
            .first
            .map { String($0).lowercased() } ?? trimmed.lowercased()
        if primary == "cmn" || primary == "jp" { return true }
        return supportedLanguages.contains(primary)
    }

    static func allSpeakers() -> [NeuTtsVoiceSpec] {
        neuttsBuiltinVoices()
    }

    static func builtinVoices(for language: String) -> [NeuTtsVoice] {
        guard !deviceUnsupported, supportsLanguage(language) else { return [] }
        let want = neuttsNormalizeLanguage(raw: language).split(separator: "-").first.map(String.init) ?? "zh"
        return allSpeakers()
            .filter { $0.lang.lowercased() == want.lowercased() }
            .map(NeuTtsVoice.init(spec:))
    }

    static func defaultNarrator(for language: String) -> NeuTtsVoice? {
        guard isReadyToSpeak, supportsLanguage(language) else { return nil }
        let list = builtinVoices(for: language)
        return list.first(where: { $0.spec.narrator }) ?? list.first
    }

    static func find(_ id: String) -> NeuTtsVoice? {
        guard id.hasPrefix("neutts.") else { return nil }
        return allSpeakers().first(where: { $0.id == id }).map(NeuTtsVoice.init(spec:))
    }

    @concurrent
    static func ensureInstalled(
        into dataDir: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard !deviceUnsupported else { throw NeuTtsModelError.unsupported }
        let target = folder(dataDir)
        if installed(dataDir) {
            progress(1.0)
            return
        }
        try await LiveVoiceModel.ensureArchive(
            into: target,
            folderName: folderName,
            defaultURL: baseBundleURL,
            digest: baseBundleDigest,
            debugKey: "debugNeuTtsURL",
            expectedBytes: baseBundleBytes,
            progress: progress
        )
    }

    @concurrent
    static func ensureEncoderInstalled(
        into dataDir: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard !deviceUnsupported else { throw NeuTtsModelError.unsupported }
        let target = encoderModelURL(dataDir)
        if FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
            progress(1.0)
            return
        }
        let dir = folder(dataDir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let partFile = dir.appending(path: ".\(encoderFileName).part")
        let alreadyOnDisk = ModelDownload.fileSize(partFile) ?? 0
        let free = (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        if let free, free + alreadyOnDisk < encoderBytes + 32 * 1024 * 1024 {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let urls = ModelDownload.candidateURLs(for: encoderFileName, officialURL: encoderURL)
        try await ModelDownload.downloadWithResume(
            urls: urls,
            to: partFile,
            expectedBytes: encoderBytes,
            expectedBlake3: encoderDigest.isEmpty ? nil : encoderDigest
        ) { done, total in
            let denom = max(total, encoderBytes, 1)
            progress(min(1, max(0, Double(done) / Double(denom))))
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: partFile, to: target)
        progress(1.0)
    }

    @concurrent
    static func ensureSupplementalArchive(
        into dataDir: URL,
        assetName: String,
        defaultURL: URL,
        digest: String,
        expectedBytes: Int64,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard !deviceUnsupported else { throw NeuTtsModelError.unsupported }
        let dir = folder(dataDir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let partFile = dir.appending(path: ".\(assetName).part")
        let alreadyOnDisk = ModelDownload.fileSize(partFile) ?? 0
        let free = (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        if let free, free + alreadyOnDisk < expectedBytes * 2 {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let urls = ModelDownload.candidateURLs(for: assetName, officialURL: defaultURL)
        try await ModelDownload.downloadWithResume(
            urls: urls,
            to: partFile,
            expectedBytes: expectedBytes,
            expectedBlake3: digest.isEmpty ? nil : digest
        ) { done, total in
            let denom = max(total, expectedBytes, 1)
            progress(min(0.95, max(0, Double(done) / Double(denom) * 0.95)))
        }
        progress(0.97)
        let unpack = dir.appending(path: ".unpack-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: unpack) }
        try unpackModel(zip: partFile.path(percentEncoded: false), to: unpack.path(percentEncoded: false))
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: unpack, includingPropertiesForKeys: nil)) ?? []
        for item in items {
            let dst = dir.appending(path: item.lastPathComponent)
            try? fm.removeItem(at: dst)
            try fm.moveItem(at: item, to: dst)
        }
        try? fm.removeItem(at: partFile)
        progress(1.0)
    }

    @concurrent
    static func ensureAneInstalled(
        into dataDir: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        if aneInstalled(dataDir) {
            progress(1.0)
            return
        }
        try await ensureSupplementalArchive(
            into: dataDir,
            assetName: "neutts-mini-1-ane.zip",
            defaultURL: aneBundleURL,
            digest: aneBundleDigest,
            expectedBytes: aneBundleBytes,
            progress: progress
        )
    }

    @concurrent
    static func ensureJapaneseInstalled(
        into dataDir: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        if japaneseInstalled(dataDir) {
            progress(1.0)
            return
        }
        try await ensureSupplementalArchive(
            into: dataDir,
            assetName: "neutts-mini-1-ja.zip",
            defaultURL: jaBundleURL,
            digest: jaBundleDigest,
            expectedBytes: jaBundleBytes,
            progress: progress
        )
    }
}

nonisolated enum NeuTtsModelError: LocalizedError {
    case unsupported
    case runtimeMissing
    case notInstalled
    case japaneseDictMissing
    case voiceFileMissing

    var errorDescription: String? {
        switch self {
        case .unsupported:
            String(localized: "当前设备不支持 NeuTTS 离线语音")
        case .runtimeMissing:
            String(localized: "当前构建未内置 NeuTTS 原生推理库")
        case .notInstalled:
            String(localized: "NeuTTS 离线语音包尚未下载")
        case .japaneseDictMissing:
            String(localized: "日文离线朗读需要先下载日文词典（约 107 MB）")
        case .voiceFileMissing:
            String(localized: "未找到对应的 NeuTTS 音色文件")
        }
    }
}

/// 持有单个 `NeuTtsEngine` 实例，串行执行合成与本地克隆编码，并支持随时取消或释放。
actor NeuTtsEngineHost {
    static let shared = NeuTtsEngineHost()

    private var held: (dataDir: URL, engine: NeuTtsEngine)?

    private func openIfNeeded(dataDir: URL) throws -> NeuTtsEngine {
        if let held, held.dataDir == dataDir {
            return held.engine
        }
        guard NeuTtsModel.installed(dataDir) else {
            throw NeuTtsModelError.notInstalled
        }
        guard NeuTtsModel.runtimeAvailable() else {
            throw NeuTtsModelError.runtimeMissing
        }
        let engine = try NeuTtsEngine.open(
            backbonePath: NeuTtsModel.backboneURL(dataDir).path(percentEncoded: false),
            decoderPath: NeuTtsModel.decoderURL(dataDir).path(percentEncoded: false),
            dataDir: NeuTtsModel.dataDirPath(in: dataDir),
            threads: 0,
            useNeuralEngine: NeuTtsModel.aneInstalled(dataDir),
            hintDir: NeuTtsModel.effectiveHintDir(dataDir: dataDir)
        )
        held = (dataDir, engine)
        return engine
    }

    func computeBackend() -> NeuTtsCompute? {
        held?.engine.computeBackend()
    }

    func synthesize(
        dataDir: URL,
        voicePath: String,
        transcript: String,
        voiceLang: String,
        text: String,
        textLang: String,
        seed: UInt64 = 0
    ) throws -> NeuTtsAudio {
        let engine = try openIfNeeded(dataDir: dataDir)
        return try engine.synthesize(
            voicePath: voicePath,
            transcript: transcript,
            voiceLang: voiceLang,
            text: text,
            textLang: textLang,
            seed: seed
        )
    }

    func createVoice(
        dataDir: URL,
        samples: [Float],
        sampleRate: UInt32,
        transcript: String,
        lang: String,
        outPath: String
    ) throws -> [NeuTtsVoiceWarning] {
        let engine = try openIfNeeded(dataDir: dataDir)
        let encPath = NeuTtsModel.encoderModelURL(dataDir).path(percentEncoded: false)
        return try engine.createVoice(
            encoderPath: encPath,
            samples: samples,
            sampleRate: sampleRate,
            transcript: transcript,
            lang: lang,
            outPath: outPath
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

/// NeuTTS Mini 1 离线模型与可选扩展包的下载状态管理器。
@MainActor @Observable
final class NeuTtsDownload {
    static let shared = NeuTtsDownload()

    enum Phase: Equatable {
        case unsupported
        case idle
        case downloading(Double)
        case paused(Double)
        case ready
        case failed

        enum Kind: Equatable { case unsupported, idle, downloading, paused, ready, failed }

        var kind: Kind {
            switch self {
            case .unsupported: .unsupported
            case .idle: .idle
            case .downloading: .downloading
            case .paused: .paused
            case .ready: .ready
            case .failed: .failed
            }
        }
    }

    private static let pendingVoiceKey = "neutts.pendingVoice"

    private(set) var runtimeAvailable = NeuTtsModel.cachedRuntimeAvailable() ?? false
    private(set) var phase: Phase = NeuTtsModel.deviceUnsupported ? .unsupported : .idle
    private(set) var encoderPhase: Phase = NeuTtsModel.deviceUnsupported ? .unsupported : .idle
    private(set) var anePhase: Phase = NeuTtsModel.deviceUnsupported ? .unsupported : .idle
    private(set) var jaPhase: Phase = NeuTtsModel.deviceUnsupported ? .unsupported : .idle
    private(set) var pendingVoice: [String: String] = [:]

    @ObservationIgnored private var runID: UInt64 = 0
    @ObservationIgnored private var baseTask: Task<Void, Never>?
    @ObservationIgnored private var encoderTask: Task<Void, Never>?
    @ObservationIgnored private var aneTask: Task<Void, Never>?
    @ObservationIgnored private var jaTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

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
        return NeuTtsModel.allSpeakers().first(where: { $0.id == id })?.name
    }

    /// Snapshots and clears queued voice selections BEFORE posting `Player.voicePreferenceChanged`
    /// to prevent synchronous re-entrancy (`LESSONS.md`).
    func applyPendingVoices() {
        guard !pendingVoice.isEmpty else { return }
        let pending = pendingVoice
        pendingVoice.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.pendingVoiceKey)
        for (bookKey, voiceID) in pending {
            let lang = bookKey.hasPrefix("player.voice.")
                ? String(bookKey.dropFirst("player.voice.".count))
                : bookKey
            Player.saveVoicePreference(voiceID, for: lang, notify: false)
        }
        NotificationCenter.default.post(name: Player.voicePreferenceChanged, object: nil)
    }

    func refresh() {
        if NeuTtsModel.deviceUnsupported {
            runtimeAvailable = false
            phase = .unsupported
            encoderPhase = .unsupported
            anePhase = .unsupported
            jaPhase = .unsupported
            return
        }
        let dataDir = LiveVoiceModel.context?.dataDir
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            let ok = await NeuTtsModel.probeRuntimeAvailable()
            guard !Task.isCancelled, let self else { return }
            self.runtimeAvailable = ok
            guard let dataDir else { return }
            if case .downloading = self.phase { } else if case .paused = self.phase {
                if NeuTtsModel.installed(dataDir) {
                    self.phase = .ready
                    if ok { self.applyPendingVoices() }
                }
            } else {
                let installed = NeuTtsModel.installed(dataDir)
                self.phase = installed ? .ready : .idle
                if installed && ok {
                    self.applyPendingVoices()
                }
            }
            if case .downloading = self.encoderPhase { } else {
                self.encoderPhase = NeuTtsModel.encoderInstalled(dataDir) ? .ready : .idle
            }
            if case .downloading = self.anePhase { } else {
                self.anePhase = NeuTtsModel.aneInstalled(dataDir) ? .ready : .idle
            }
            if case .downloading = self.jaPhase { } else {
                self.jaPhase = NeuTtsModel.japaneseInstalled(dataDir) ? .ready : .idle
            }
        }
    }

    func start() {
        guard !NeuTtsModel.deviceUnsupported, baseTask == nil, let ctx = LiveVoiceModel.context else { return }
        let dataDir = ctx.dataDir
        if NeuTtsModel.installed(dataDir) {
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
        baseTask = Task { [weak self] in
            defer {
                if let self, self.runID == currentRun { self.baseTask = nil }
            }
            do {
                try await NeuTtsModel.ensureInstalled(into: dataDir) { frac in
                    relay.send(frac)
                }
                guard let self, self.runID == currentRun else { return }
                self.phase = NeuTtsModel.installed(dataDir) ? .ready : .failed
                if self.phase == .ready {
                    self.applyPendingVoices()
                    NotificationCenter.default.post(name: NeuTtsModel.ready, object: nil)
                }
            } catch is CancellationError {
                if let self, self.runID == currentRun, self.phase != .ready, self.phase.kind != .paused {
                    self.phase = .idle
                }
            } catch {
                if let self, self.runID == currentRun { self.phase = .failed }
            }
        }
    }

    func pause() {
        guard case .downloading(let frac) = phase else { return }
        runID &+= 1
        baseTask?.cancel()
        baseTask = nil
        phase = .paused(frac)
    }

    func cancel() {
        runID &+= 1
        baseTask?.cancel()
        baseTask = nil
        if phase != .ready { phase = .idle }
    }

    func startEncoder() {
        guard !NeuTtsModel.deviceUnsupported, encoderTask == nil, let ctx = LiveVoiceModel.context else { return }
        let dataDir = ctx.dataDir
        if NeuTtsModel.encoderInstalled(dataDir) { encoderPhase = .ready; return }
        encoderPhase = .downloading(0)
        let relay = ModelDownload.ProgressRelay { [weak self] frac in
            guard let self, case .downloading = self.encoderPhase else { return }
            self.encoderPhase = .downloading(frac)
        }
        encoderTask = Task { [weak self] in
            defer { self?.encoderTask = nil }
            do {
                try await NeuTtsModel.ensureEncoderInstalled(into: dataDir) { relay.send($0) }
                self?.encoderPhase = NeuTtsModel.encoderInstalled(dataDir) ? .ready : .failed
            } catch is CancellationError {
                self?.encoderPhase = NeuTtsModel.encoderInstalled(dataDir) ? .ready : .idle
            } catch {
                self?.encoderPhase = .failed
            }
        }
    }

    func cancelEncoder() {
        encoderTask?.cancel()
        encoderTask = nil
        if encoderPhase != .ready { encoderPhase = .idle }
    }

    func startAne() {
        guard !NeuTtsModel.deviceUnsupported, aneTask == nil, let ctx = LiveVoiceModel.context else { return }
        let dataDir = ctx.dataDir
        if NeuTtsModel.aneInstalled(dataDir) { anePhase = .ready; return }
        anePhase = .downloading(0)
        let relay = ModelDownload.ProgressRelay { [weak self] frac in
            guard let self, case .downloading = self.anePhase else { return }
            self.anePhase = .downloading(frac)
        }
        aneTask = Task { [weak self] in
            defer { self?.aneTask = nil }
            do {
                try await NeuTtsModel.ensureAneInstalled(into: dataDir) { relay.send($0) }
                await NeuTtsEngineHost.shared.close()
                self?.anePhase = NeuTtsModel.aneInstalled(dataDir) ? .ready : .failed
            } catch is CancellationError {
                self?.anePhase = NeuTtsModel.aneInstalled(dataDir) ? .ready : .idle
            } catch {
                self?.anePhase = .failed
            }
        }
    }

    func cancelAne() {
        aneTask?.cancel()
        aneTask = nil
        if anePhase != .ready { anePhase = .idle }
    }

    func startJapanese() {
        guard !NeuTtsModel.deviceUnsupported, jaTask == nil, let ctx = LiveVoiceModel.context else { return }
        let dataDir = ctx.dataDir
        if NeuTtsModel.japaneseInstalled(dataDir) { jaPhase = .ready; return }
        jaPhase = .downloading(0)
        let relay = ModelDownload.ProgressRelay { [weak self] frac in
            guard let self, case .downloading = self.jaPhase else { return }
            self.jaPhase = .downloading(frac)
        }
        jaTask = Task { [weak self] in
            defer { self?.jaTask = nil }
            do {
                try await NeuTtsModel.ensureJapaneseInstalled(into: dataDir) { relay.send($0) }
                self?.jaPhase = NeuTtsModel.japaneseInstalled(dataDir) ? .ready : .failed
            } catch is CancellationError {
                self?.jaPhase = NeuTtsModel.japaneseInstalled(dataDir) ? .ready : .idle
            } catch {
                self?.jaPhase = .failed
            }
        }
    }

    func cancelJapanese() {
        jaTask?.cancel()
        jaTask = nil
        if jaPhase != .ready { jaPhase = .idle }
    }

    func removeAll() {
        cancel()
        cancelEncoder()
        cancelAne()
        cancelJapanese()
        guard let ctx = LiveVoiceModel.context else { return }
        let dir = ctx.dataDir
        Task {
            await NeuTtsEngineHost.shared.close()
            let modelsDir = Aligner.folder(dir)
            try? FileManager.default.removeItem(at: NeuTtsModel.folder(dir))
            try? FileManager.default.removeItem(at: modelsDir.appending(path: ".\(NeuTtsModel.folderName).zip.part"))
            await MainActor.run { self.refresh() }
        }
    }
}

/// NeuTTS Mini 1 内置 9 语离线旁白语音。
nonisolated struct NeuTtsVoice: Voice {
    let spec: NeuTtsVoiceSpec

    var id: String { spec.id }
    var name: String { spec.name }
    var qualityName: String? { String(localized: "NeuTTS 离线") }
    var isOffline: Bool { true }
    var summaryLine: String { spec.summary }

    func speaks(_ language: String) -> Bool {
        guard NeuTtsModel.supportsLanguage(language) else { return false }
        let want = neuttsNormalizeLanguage(raw: language).split(separator: "-").first.map(String.init) ?? ""
        return spec.lang.lowercased() == want.lowercased()
    }

    @concurrent func render(_ text: String, language: String) async throws -> Speech? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let ctx = LiveVoiceModel.context, NeuTtsModel.installed(ctx.dataDir) else {
            throw NeuTtsModelError.notInstalled
        }
        let targetLang = neuttsNormalizeLanguage(raw: language.isEmpty ? spec.lang : language)
        if targetLang == "ja", !NeuTtsModel.japaneseInstalled(ctx.dataDir) {
            throw NeuTtsModelError.japaneseDictMissing
        }
        let voiceURL = NeuTtsModel.voiceFileURL(for: spec.voiceKey, in: ctx.dataDir)
        guard FileManager.default.fileExists(atPath: voiceURL.path(percentEncoded: false)) else {
            throw NeuTtsModelError.voiceFileMissing
        }
        let audio = try await NeuTtsEngineHost.shared.synthesize(
            dataDir: ctx.dataDir,
            voicePath: voiceURL.path(percentEncoded: false),
            transcript: spec.transcript,
            voiceLang: spec.lang,
            text: trimmed,
            textLang: targetLang
        )
        guard !audio.samples.isEmpty else { return nil }
        return CardVoice.speech(from: audio.samples, sampleRate: Double(audio.sampleRate))
    }
}

/// NeuTTS Mini 1 本地克隆音色（由用户录制的 `VoiceCard` 编译生成 `.mtv`，100% 离线朗读）。
nonisolated struct NeuTtsClonedVoice: Voice {
    let id: String
    let name: String
    let voiceURL: URL
    let transcript: String
    let voiceLang: String

    var qualityName: String? { String(localized: "NeuTTS 本地克隆") }
    var isOffline: Bool { true }

    func speaks(_ language: String) -> Bool {
        NeuTtsModel.supportsLanguage(language)
    }

    @concurrent func render(_ text: String, language: String) async throws -> Speech? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let ctx = LiveVoiceModel.context, NeuTtsModel.installed(ctx.dataDir) else {
            throw NeuTtsModelError.notInstalled
        }
        let targetLang = neuttsNormalizeLanguage(raw: language.isEmpty ? voiceLang : language)
        if targetLang == "ja", !NeuTtsModel.japaneseInstalled(ctx.dataDir) {
            throw NeuTtsModelError.japaneseDictMissing
        }
        let audio = try await NeuTtsEngineHost.shared.synthesize(
            dataDir: ctx.dataDir,
            voicePath: voiceURL.path(percentEncoded: false),
            transcript: transcript,
            voiceLang: voiceLang,
            text: trimmed,
            textLang: targetLang
        )
        guard !audio.samples.isEmpty else { return nil }
        return CardVoice.speech(from: audio.samples, sampleRate: Double(audio.sampleRate))
    }
}

/// 语阅离线语音页顶部的 NeuTTS Mini 1 准备横幅（与 `KokoroPrepBanner` 同样式）。
struct NeuTtsPrepBanner: View {
    let language: String
    var alwaysShowIdle = true
    var pill = false
    var pendingName: String? = nil
    private var download: NeuTtsDownload { .shared }

    var body: some View {
        Group { content }
            .animation(YYMotion.standard, value: download.phase.kind)
    }

    @ViewBuilder private var content: some View {
        if NeuTtsModel.supportsLanguage(language), !NeuTtsModel.deviceUnsupported {
            if !download.runtimeAvailable && !NeuTtsModel.isInstalled {
                line {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("NeuTTS Mini 1 · 约 \(NeuTtsModel.totalMegabytes) MB")
                                .font(.yy(size: 12, weight: .semibold))
                                .foregroundStyle(YYColor.t1)
                                .lineLimit(1)
                            SettingsPill(String(localized: "本机离线"), tone: .quiet)
                        }
                        Text("9 语 22 音色 · 超低延迟流式 · 支持本地离线克隆")
                            .font(.yy(size: 10.5))
                            .foregroundStyle(YYColor.t3)
                    }
                    Spacer(minLength: 8)
                    SettingsPill(String(localized: "待内置原生引擎"), tone: .quiet)
                }
            } else {
                switch download.phase {
                case .downloading(let frac):
                    line {
                        VStack(alignment: .leading, spacing: 1) {
                            (Text("正在下载 NeuTTS 离线语音 ")
                                .foregroundStyle(YYColor.t1)
                                + Text("\(Int((frac * 100).rounded()))%")
                                .fontWeight(.semibold)
                                .foregroundStyle(YYTint.standard.accent))
                                .monospacedDigit()
                            Text(pendingName.map { String(localized: "下载完成后将自动启用「\($0)」") }
                                ?? String(localized: "9 语 22 音色 · 约 \(NeuTtsModel.totalMegabytes) MB · 永久离线"))
                                .font(.yy(size: 10.5))
                                .foregroundStyle(YYColor.t3)
                        }
                        Spacer(minLength: 8)
                        ZStack(alignment: .leading) {
                            Capsule().fill(YYColor.line)
                            Capsule()
                                .fill(YYTint.standard.fill)
                                .frame(width: max(4, 72 * CGFloat(min(1, max(0, frac)))))
                                .animation(YYMotion.reduce ? nil : .linear(duration: 0.12), value: frac)
                        }
                        .frame(width: 72, height: 4)
                        action(String(localized: "暂停"), color: YYColor.t2) { download.pause() }
                    }

                case .paused(let frac):
                    line {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("已暂停下载 NeuTTS 离线语音 \(Int((frac * 100).rounded()))%")
                                .monospacedDigit()
                                .font(.yy(size: 12, weight: .medium))
                                .foregroundStyle(YYColor.t1)
                            Text("支持断点续传，随时点击继续")
                                .font(.yy(size: 10.5))
                                .foregroundStyle(YYColor.t3)
                        }
                        Spacer(minLength: 8)
                        action(String(localized: "继续下载"), color: YYTint.standard.accent) { download.start() }
                    }

                case .idle where alwaysShowIdle || !NeuTtsModel.isInstalled:
                    line {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("下载 NeuTTS Mini 1 离线语音 · 约 \(NeuTtsModel.totalMegabytes) MB")
                                    .font(.yy(size: 12, weight: .semibold))
                                    .foregroundStyle(YYColor.t1)
                                    .lineLimit(1)
                                SettingsPill(String(localized: "本机离线"), tone: .quiet)
                            }
                            Text("9 语 22 音色 · 超低延迟流式出声 · 支持本地离线克隆")
                                .font(.yy(size: 10.5))
                                .foregroundStyle(YYColor.t3)
                        }
                        Spacer(minLength: 8)
                        action(String(localized: "一键下载"), color: YYTint.standard.accent) { download.start() }
                    }

                case .failed:
                    line {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("NeuTTS 语音包未完成下载（支持断点续传）")
                                .font(.yy(size: 12, weight: .medium))
                                .foregroundStyle(YYColor.t1)
                            Text("可随时重试，或先使用 Kokoro / 系统语音")
                                .font(.yy(size: 10.5))
                                .foregroundStyle(YYColor.t3)
                        }
                        Spacer(minLength: 8)
                        action(String(localized: "继续下载"), color: YYColor.danger) { download.start() }
                    }

                default:
                    EmptyView()
                }
            }
        }
    }

    private func line<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 8) { c() }
            .font(.yy(size: 11.5))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(YYColor.card, in: .rect(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(YYColor.line, lineWidth: 0.5))
    }

    @ViewBuilder
    private func action(_ title: String, color: Color, _ run: @escaping () -> Void) -> some View {
        if pill {
            Button(title, action: run)
                .buttonStyle(YYButtonStyle(kind: color == YYColor.danger ? .danger : .soft, size: .small, height: 26))
        } else {
            Button(action: run) {
                Text(title)
                    .font(.yy(size: 11.5, weight: .semibold))
                    .foregroundStyle(color)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(color.opacity(0.11), in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
        }
    }
}
