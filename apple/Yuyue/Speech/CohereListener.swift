import Foundation
import Observation
import Synchronization
import YuyueCore

/// 离线语音识别偏好引擎（Mac / iOS）。
enum AsrEnginePref: String, CaseIterable, Sendable {
    case auto
    case cohere
    case system

    var title: String {
        switch self {
        case .auto: String(localized: "自动（优先本机 Cohere 2.0）")
        case .cohere: String(localized: "Cohere Transcribe 2.0")
        case .system: String(localized: "系统自带语音识别")
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: String(localized: "自动")
        case .cohere: "Cohere 2.0"
        case .system: String(localized: "系统识别")
        }
    }

    var summary: String {
        switch self {
        case .auto: String(localized: "已下载识别模型时优先使用，粤语与未支持的语种自动切换系统识别")
        case .cohere: String(localized: "始终使用本机 Cohere 2.0（播客与有声书首次转写按需准备模型，支持中英日韩等 14 语）")
        case .system: String(localized: "始终使用系统自带语音识别（粤语推荐）")
        }
    }
}

private actor CohereDownloadGate {
    private var inFlight: Task<Void, Error>?
    private var listeners: [UUID: @Sendable (Double) -> Void] = [:]

    func ensure(
        progress: @escaping @Sendable (Double) -> Void,
        runner: @escaping @Sendable (@escaping @Sendable (Double) -> Void) async throws -> Void
    ) async throws {
        let id = UUID()
        listeners[id] = progress

        let task: Task<Void, Error>
        let ownsTask: Bool
        if let existing = inFlight {
            task = existing
            ownsTask = false
        } else {
            let created = Task<Void, Error> {
                try await runner { frac in
                    Task { await self.broadcast(frac) }
                }
            }
            inFlight = created
            task = created
            ownsTask = true
        }
        defer {
            listeners.removeValue(forKey: id)
            if ownsTask {
                inFlight = nil
            }
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { await self.handleListenerCancelled(id: id) }
        }
    }

    func cancel() {
        inFlight?.cancel()
        inFlight = nil
        listeners.removeAll()
    }

    private func handleListenerCancelled(id: UUID) {
        listeners.removeValue(forKey: id)
        if listeners.isEmpty {
            inFlight?.cancel()
            inFlight = nil
        }
    }

    private func broadcast(_ frac: Double) {
        for cb in listeners.values {
            cb(frac)
        }
    }
}

/// Cohere Transcribe 2.0 模型档位：轻量 Nano（319 MB，全平台默认）或高精度 2.0 Full（1.3 GB，混语精听）。
nonisolated enum AsrModelTier: String, CaseIterable, Sendable {
    case nano
    case full

    var title: String {
        switch self {
        case .nano: String(localized: "轻量通用 · Nano (319 MB)")
        case .full: String(localized: "高清精听 · 2.0 Full (1.3 GB)")
        }
    }

    var shortTitle: String {
        switch self {
        case .nano: String(localized: "轻量通用")
        case .full: String(localized: "高清精听")
        }
    }

    var summary: String {
        switch self {
        case .nano: String(localized: "轻量离线语音识别模型，启动快、占用内存少，适合日常播客与各类设备通用")
        case .full: String(localized: "高精度离线语音识别模型，中英混讲与外语精听更准确，建议 8 GB 及以上内存设备使用")
        }
    }

    var fileName: String {
        switch self {
        case .nano: "cohere-transcribe-2.0-nano-Q4_K_M.gguf"
        case .full: "cohere-transcribe-2.0-Q4_K_M.gguf"
        }
    }

    var officialURL: URL {
        switch self {
        case .nano: URL(string: "https://github.com/inokoru/yuyue/releases/download/models-1/cohere-transcribe-2.0-nano-Q4_K_M.gguf")!
        case .full: URL(string: "https://github.com/inokoru/yuyue/releases/download/models-1/cohere-transcribe-2.0-Q4_K_M.gguf")!
        }
    }

    var hfURL: URL {
        switch self {
        case .nano: URL(string: "https://huggingface.co/handy-computer/cohere-transcribe-2.0-nano-gguf/resolve/main/cohere-transcribe-2.0-nano-Q4_K_M.gguf")!
        case .full: URL(string: "https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf/resolve/main/cohere-transcribe-2.0-Q4_K_M.gguf")!
        }
    }

    var digest: String {
        switch self {
        case .nano: "ad4afeba0dd8b069d64edc4dc69e6f98d130052c7dca7f9ee978dfbf69501cea"
        case .full: "sha256:27ce7f9d9a69bf00353e8d69a17a4a79f070fad993a3e836ab76514589da8890"
        }
    }

    var bytes: Int64 {
        switch self {
        case .nano: 334_728_224
        case .full: 1_404_711_296
        }
    }

    var totalMegabytes: Int {
        switch self {
        case .nano: 319
        case .full: 1340
        }
    }

    static var fullSupportedOnDevice: Bool {
        #if os(iOS)
        ProcessInfo.processInfo.physicalMemory >= 7_500_000_000
        #else
        ProcessInfo.processInfo.physicalMemory >= 8_000_000_000
        #endif
    }
}

/// 基于 `transcribe.cpp v0.6.0` + `Cohere Transcribe 2.0 Nano / Full (Q4_K_M)` 的本机离线语音识别，
/// 支持批处理 GPU 加速、可选 Silero 神经 VAD（1.2 MB）与 Sortformer 说话人分离（133 MB）。
nonisolated enum CohereListener {
    static let file = AsrModelTier.nano.fileName
    static let fullFile = AsrModelTier.full.fileName

    // Optional Silero neural VAD (1.2 MB, MIT) for filtering BGM / intros cleanly.
    static let vadFile = "silero-vad-v6.2-F32.gguf"
    static let vadURL = URL(string: "https://github.com/inokoru/yuyue/releases/download/models-1/silero-vad-v6.2-F32.gguf")!
    static let vadHfURL = URL(string: "https://huggingface.co/handy-computer/silero-vad-v6.2-gguf/resolve/main/silero-vad-v6.2-F32.gguf")!
    static let vadDigest = "sha256:0d871a800c420fdd5d1b17a3aea4296d1c39608f0ff4a9295eb76457eb1c88e6"
    static let vadBytes: Int64 = 1_241_056

    // Optional NVIDIA Sortformer 4-speaker diarizer (133 MB, NVIDIA Open Model License).
    static let diarizeFile = "diar_streaming_sortformer_4spk-v2.1-Q8_0.gguf"
    static let diarizeURL = URL(string: "https://github.com/inokoru/yuyue/releases/download/models-1/diar_streaming_sortformer_4spk-v2.1-Q8_0.gguf")!
    static let diarizeHfURL = URL(string: "https://huggingface.co/handy-computer/diar_streaming_sortformer_4spk-v2.1-gguf/resolve/main/diar_streaming_sortformer_4spk-v2.1-Q8_0.gguf")!
    static let diarizeDigest = "sha256:a5dacdc650790266c7a362e54e6bf51952015487edaa606c4e11632bc32442a9"
    static let diarizeBytes: Int64 = 139_310_336
    static let diarizeMegabytes = 133

    static let ready = Notification.Name("yuyue.cohereAsrReady")

    static let enginePrefKey = "asr.engine"
    static let cleanModeKey = "asr.cleanMode"
    static let modelTierKey = "asr.modelTier"
    static let diarizeEnabledKey = "asr.diarizeEnabled"

    /// All managed model filenames (including `.part` siblings) for Settings storage cleanup.
    static var allManagedModelFiles: [String] {
        [file, fullFile, vadFile, diarizeFile]
    }

    /// Low-memory guard: require >= 3 GB RAM on iOS so model load + KV cache stays comfortable.
    #if os(iOS)
    static let deviceUnsupported = ProcessInfo.processInfo.physicalMemory < 3_000_000_000
    #else
    static let deviceUnsupported = false
    #endif

    static var hintDir: String? { Bundle.main.privateFrameworksPath }

    static var enginePref: AsrEnginePref {
        get {
            guard let raw = UserDefaults.standard.string(forKey: enginePrefKey),
                  let pref = AsrEnginePref(rawValue: raw) else { return .auto }
            return pref
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: enginePrefKey)
        }
    }

    static var modelTier: AsrModelTier {
        get {
            guard let raw = UserDefaults.standard.string(forKey: modelTierKey),
                  let tier = AsrModelTier(rawValue: raw) else { return .nano }
            if tier == .full && !AsrModelTier.fullSupportedOnDevice { return .nano }
            return tier
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: modelTierKey)
        }
    }

    static var cleanMode: Bool {
        get {
            guard UserDefaults.standard.object(forKey: cleanModeKey) != nil else { return true }
            return UserDefaults.standard.bool(forKey: cleanModeKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: cleanModeKey)
        }
    }

    static var diarizeEnabled: Bool {
        get {
            guard UserDefaults.standard.object(forKey: diarizeEnabledKey) != nil else { return true }
            return UserDefaults.standard.bool(forKey: diarizeEnabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: diarizeEnabledKey)
        }
    }

    static func modelURL(_ dataDir: URL, tier: AsrModelTier = modelTier) -> URL {
        Aligner.folder(dataDir).appending(path: tier.fileName)
    }

    static func partURL(_ dataDir: URL, tier: AsrModelTier = modelTier) -> URL {
        Aligner.folder(dataDir).appending(path: ".\(tier.fileName).part")
    }

    static func vadModelURL(_ dataDir: URL) -> URL {
        Aligner.folder(dataDir).appending(path: vadFile)
    }

    static func diarizeModelURL(_ dataDir: URL) -> URL {
        Aligner.folder(dataDir).appending(path: diarizeFile)
    }

    /// Resolves the best installed Cohere GGUF matching the user's preferred tier (falling back to
    /// Nano if Full is selected but not yet downloaded, or vice versa).
    static func activeModelURL(_ dataDir: URL) -> URL? {
        guard !deviceUnsupported else { return nil }
        let preferred = modelURL(dataDir, tier: modelTier)
        if FileManager.default.fileExists(atPath: preferred.path(percentEncoded: false)) {
            return preferred
        }
        let alt: AsrModelTier = (modelTier == .full) ? .nano : .full
        let fallback = modelURL(dataDir, tier: alt)
        if FileManager.default.fileExists(atPath: fallback.path(percentEncoded: false)) {
            return fallback
        }
        return nil
    }

    static func installed(_ dataDir: URL, tier: AsrModelTier) -> Bool {
        guard !deviceUnsupported else { return false }
        return FileManager.default.fileExists(atPath: modelURL(dataDir, tier: tier).path(percentEncoded: false))
    }

    static func installed(_ dataDir: URL) -> Bool {
        activeModelURL(dataDir) != nil
    }

    static func vadInstalled(_ dataDir: URL) -> Bool {
        !deviceUnsupported && FileManager.default.fileExists(atPath: vadModelURL(dataDir).path(percentEncoded: false))
    }

    static func diarizeInstalled(_ dataDir: URL) -> Bool {
        !deviceUnsupported && FileManager.default.fileExists(atPath: diarizeModelURL(dataDir).path(percentEncoded: false))
    }

    private static let runtimeCached = Mutex<Bool?>(nil)

    static func cachedRuntimeAvailable() -> Bool? {
        guard !deviceUnsupported else { return false }
        return runtimeCached.withLock { $0 }
    }

    static func runtimeAvailable() -> Bool {
        guard !deviceUnsupported else { return false }
        #if os(iOS)
        // The core caches the ABI binding and can also report a later backend failure.
        let ok = cohereAsrRuntimeAvailable(hintDir: hintDir)
        runtimeCached.withLock { $0 = ok }
        return ok
        #else
        if let cached = runtimeCached.withLock({ $0 }) { return cached }
        let ok = cohereAsrRuntimeAvailable(hintDir: hintDir)
        runtimeCached.withLock { $0 = ok }
        return ok
        #endif
    }

    @concurrent static func probeRuntimeAvailable() async -> Bool {
        runtimeAvailable()
    }

    static let supportedLanguages: Set<String> = Set(cohereAsrSupportedLanguages())

    /// Preserves all 14 Cohere languages + Cantonese (`yue`), defaulting blank/unknown to `"auto"`.
    static func normalizeRequestLanguage(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.caseInsensitiveCompare("auto") == .orderedSame {
            return "auto"
        }
        return trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { String($0).lowercased() } ?? trimmed.lowercased()
    }

    static func supportsLanguage(_ lang: String) -> Bool {
        let trimmed = lang.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.caseInsensitiveCompare("auto") == .orderedSame {
            return true
        }
        let primary = trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { String($0).lowercased() } ?? trimmed.lowercased()
        return supportedLanguages.contains(primary)
    }

    /// True when the local Cohere runtime + model should handle this transcription request.
    static func shouldUse(dataDir: URL, lang: String) -> Bool {
        enginePref != .system && supportsLanguage(lang) && installed(dataDir) && runtimeAvailable()
    }

    private static let loaded = Mutex<(url: URL, session: CohereTranscriber)?>(nil)
    private static let loadedDiarizer = Mutex<(url: URL, session: CohereDiarizer)?>(nil)
    private static let lastBackend = Mutex<String?>(nil)
    #if os(iOS)
    /// Blocks cold Metal shader compilation (`CohereTranscriber.open` / `CohereDiarizer.open`)
    /// once iOS begins backgrounding or terminating, avoiding 5 s Watchdog `0x8BADF00D` kills.
    private static let backgroundSuspended = Mutex<Bool>(false)

    static func setBackgroundSuspended(_ on: Bool) {
        backgroundSuspended.withLock { $0 = on }
    }
    #endif
    private static let downloadGate = CohereDownloadGate()
    private static let fullDownloadGate = CohereDownloadGate()
    private static let vadDownloadGate = CohereDownloadGate()
    private static let diarizeDownloadGate = CohereDownloadGate()

    /// Backend name observed from the loaded/most-recent Cohere session (e.g. `"MTL0"` / `"CPU"`),
    /// safe to read from Settings UI without triggering an eager model load.
    static var cachedBackend: String? {
        lastBackend.withLock { $0 }
    }

    static func unload() {
        releaseIdleSessions(cancel: true)
    }

    static func releaseIdleSessions(cancel: Bool = false) {
        // Another job may be opening its model under the lock. Never wait for it on the UI thread.
        let transcriber = loaded.withLockIfAvailable { held -> CohereTranscriber? in
            let old = held?.session
            held = nil
            return old
        } ?? nil
        if cancel { transcriber?.cancel() }
        let diarizer = loadedDiarizer.withLockIfAvailable { held -> CohereDiarizer? in
            let old = held?.session
            held = nil
            return old
        } ?? nil
        if cancel { diarizer?.cancel() }
        // The last reference can free hundreds of MB of native resources.
        Task.detached(priority: .utility) { withExtendedLifetime((transcriber, diarizer)) {} }
    }

    static func cancelDownload(tier: AsrModelTier? = nil) {
        let targets: [AsrModelTier] = tier.map { [$0] } ?? AsrModelTier.allCases
        Task {
            for t in targets {
                let gate = (t == .full) ? fullDownloadGate : downloadGate
                await gate.cancel()
            }
        }
    }

    static func cancelVadDownload() {
        Task { await vadDownloadGate.cancel() }
    }

    static func cancelDiarizeDownload() {
        Task { await diarizeDownloadGate.cancel() }
    }

    static func deleteModel(_ dataDir: URL, tier: AsrModelTier? = nil) {
        cancelDownload(tier: tier)
        unload()
        lastBackend.withLock { $0 = nil }
        let targets: [AsrModelTier] = tier.map { [$0] } ?? AsrModelTier.allCases
        for t in targets {
            try? FileManager.default.removeItem(at: modelURL(dataDir, tier: t))
            try? FileManager.default.removeItem(at: partURL(dataDir, tier: t))
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: ready, object: nil)
        }
    }

    static func deleteVad(_ dataDir: URL) {
        cancelVadDownload()
        unload()
        try? FileManager.default.removeItem(at: vadModelURL(dataDir))
        try? FileManager.default.removeItem(at: Aligner.folder(dataDir).appending(path: ".\(vadFile).part"))
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: ready, object: nil)
        }
    }

    static func deleteDiarize(_ dataDir: URL) {
        cancelDiarizeDownload()
        let diarizer = loadedDiarizer.withLockIfAvailable { held -> CohereDiarizer? in
            let old = held?.session
            held = nil
            return old
        } ?? nil
        diarizer?.cancel()
        try? FileManager.default.removeItem(at: diarizeModelURL(dataDir))
        try? FileManager.default.removeItem(at: Aligner.folder(dataDir).appending(path: ".\(diarizeFile).part"))
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: ready, object: nil)
        }
    }

    @concurrent
    private static func downloadAsset(
        dataDir: URL,
        fileName: String,
        officialURL: URL,
        hfURL: URL,
        expectedBytes: Int64,
        digest: String,
        gate: CohereDownloadGate,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard !deviceUnsupported else { throw AudiobookError.model }
        let target = Aligner.folder(dataDir).appending(path: fileName)
        if FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
            progress(1)
            return
        }
        try await gate.ensure(progress: progress) { report in
            if FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
                report(1)
                return
            }
            let dir = Aligner.folder(dataDir)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let partFile = dir.appending(path: ".\(fileName).part")
            let alreadyOnDisk = ModelDownload.fileSize(partFile) ?? 0
            let free = (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
            if let free, free + alreadyOnDisk < expectedBytes + 64 * 1024 * 1024 {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            var urls = ModelDownload.candidateURLs(for: fileName, officialURL: officialURL)
            for fallback in ModelDownload.huggingFaceFallbackURLs(for: hfURL) where !urls.contains(fallback) {
                urls.append(fallback)
            }
            try await ModelDownload.downloadWithResume(
                urls: urls,
                to: partFile,
                expectedBytes: expectedBytes,
                expectedBlake3: digest
            ) { done, total in
                let denom = max(total, expectedBytes, 1)
                report(min(1, max(0, Double(done) / Double(denom))))
            }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: partFile, to: target)
            report(1)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: ready, object: nil)
            }
        }
    }

    /// Downloads and verifies the selected Cohere GGUF tier (defaulting to the user's `modelTier`).
    @concurrent
    static func ensure(_ dataDir: URL, tier: AsrModelTier? = nil, progress: @escaping @Sendable (Double) -> Void) async throws {
        let chosen = tier ?? modelTier
        let gate = (chosen == .full) ? fullDownloadGate : downloadGate
        try await downloadAsset(
            dataDir: dataDir,
            fileName: chosen.fileName,
            officialURL: chosen.officialURL,
            hfURL: chosen.hfURL,
            expectedBytes: chosen.bytes,
            digest: chosen.digest,
            gate: gate,
            progress: progress
        )
        // Best-effort background fetch of tiny 1.2 MB Silero neural VAD so BGM/intros are stripped cleanly.
        if !vadInstalled(dataDir) {
            try? await ensureVad(dataDir) { _ in }
        }
    }

    @concurrent
    static func ensureVad(_ dataDir: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await downloadAsset(
            dataDir: dataDir,
            fileName: vadFile,
            officialURL: vadURL,
            hfURL: vadHfURL,
            expectedBytes: vadBytes,
            digest: vadDigest,
            gate: vadDownloadGate,
            progress: progress
        )
    }

    @concurrent
    static func ensureDiarize(_ dataDir: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await downloadAsset(
            dataDir: dataDir,
            fileName: diarizeFile,
            officialURL: diarizeURL,
            hfURL: diarizeHfURL,
            expectedBytes: diarizeBytes,
            digest: diarizeDigest,
            gate: diarizeDownloadGate,
            progress: progress
        )
    }

    private static func openSession(_ dataDir: URL) throws -> CohereTranscriber {
        guard let model = activeModelURL(dataDir) else {
            throw AsrError.Failed(kind: .modelMissing, detail: "Cohere model not installed")
        }
        let session = try loaded.withLock { held -> CohereTranscriber in
            try Task.checkCancellation()
            if let held, held.url == model {
                return held.session
            }
            #if os(iOS)
            if backgroundSuspended.withLock({ $0 }) {
                throw CancellationError()
            }
            #endif
            let opened = try CohereTranscriber.open(
                modelPath: model.path(percentEncoded: false),
                backend: .auto,
                threads: 0,
                hintDir: hintDir
            )
            try Task.checkCancellation()
            held = (model, opened)
            return opened
        }
        let vadPath = vadInstalled(dataDir) ? vadModelURL(dataDir).path(percentEncoded: false) : nil
        try? session.attachVadModel(vadModelPath: vadPath)

        let backend = session.activeBackend().trimmingCharacters(in: .whitespacesAndNewlines)
        if !backend.isEmpty {
            let changed = lastBackend.withLock { cur -> Bool in
                if cur == backend { return false }
                cur = backend
                return true
            }
            if changed {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: ready, object: nil)
                }
            }
        }
        return session
    }

    private static func openDiarizer(_ dataDir: URL) throws -> CohereDiarizer {
        let model = diarizeModelURL(dataDir)
        return try loadedDiarizer.withLock { held -> CohereDiarizer in
            try Task.checkCancellation()
            if let held, held.url == model {
                return held.session
            }
            #if os(iOS)
            if backgroundSuspended.withLock({ $0 }) {
                throw CancellationError()
            }
            #endif
            let opened = try CohereDiarizer.open(
                modelPath: model.path(percentEncoded: false),
                backend: .auto,
                threads: 0,
                hintDir: hintDir
            )
            try Task.checkCancellation()
            held = (model, opened)
            return opened
        }
    }

    /// Transcribes an in-memory PCM buffer (used by offline voice notes, companion mic, voice cut-in, and shadowing).
    @concurrent
    static func transcribeBuffer(
        _ dataDir: URL,
        samples: [Float],
        sampleRate: UInt32,
        lang: String,
        styleOverride: AsrTranscriptStyle? = nil,
        wordTimestamps: Bool = false,
        vadSplit: Bool = false
    ) async throws -> AsrTranscriptResult {
        guard supportsLanguage(lang) else {
            throw AsrError.Failed(kind: .unsupportedLanguage, detail: "Unsupported language: \(lang)")
        }
        let session = try openSession(dataDir)
        let style: AsrTranscriptStyle = styleOverride ?? (cleanMode ? .clean : .verbatim)
        let langArg: String? = {
            let trimmed = lang.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.caseInsensitiveCompare("auto") == .orderedSame { return nil }
            return trimmed
        }()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try session.transcribeSamplesDetailed(
                samples: samples,
                sampleRate: sampleRate,
                language: langArg,
                style: style,
                offsetSec: 0,
                wordTimestamps: wordTimestamps,
                vadSplit: vadSplit
            )
        } onCancel: {
            session.cancel()
        }
    }

    /// Runs continuous streaming Sortformer 4-speaker diarization over `[from, to)` of an audio file
    /// in one `diarizeSamples` pass so speaker identities never flip across chunk boundaries.
    @concurrent
    static func diarizeFile(
        _ dataDir: URL,
        url: URL,
        from: Double,
        to: Double,
        offset: Double = 0
    ) async throws -> [SpeakerTurn] {
        guard diarizeEnabled, diarizeInstalled(dataDir), runtimeAvailable() else { return [] }
        let start = max(0, from - offset)
        let end = max(start, to - offset)
        guard end > start + 0.25 else { return [] }
        let diarizer = try openDiarizer(dataDir)
        let wave = try Aligner.Wave(url, from: start)
        let stop = Int((end * Aligner.rate).rounded(.up))
        var cursor = Int((start * Aligner.rate).rounded(.down))
        let readStep = Int(60.0 * Aligner.rate)
        var fullPcm: [Float] = []
        fullPcm.reserveCapacity(max(0, min(stop - cursor, Int(3600.0 * Aligner.rate))))
        let baseOffset = offset + Double(cursor) / Aligner.rate
        while cursor < stop {
            try Task.checkCancellation()
            let wantEnd = min(stop, cursor + readStep)
            try wave.fill(to: wantEnd)
            let sliceEnd = min(wantEnd, wave.end)
            guard sliceEnd > cursor else { break }
            fullPcm.append(contentsOf: wave.copy(cursor, sliceEnd))
            cursor = sliceEnd
            wave.drop(before: cursor)
            if sliceEnd < wantEnd { break }
        }
        guard fullPcm.count >= 1600 else { return [] }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try diarizer.diarizeSamples(samples: fullPcm, sampleRate: UInt32(Aligner.rate), offsetSec: baseOffset)
        } onCancel: {
            diarizer.cancel()
        }
    }

    @concurrent
    static func transcribeFileDetailed(
        _ dataDir: URL,
        url: URL,
        spans: [AudioSpan],
        lang: String,
        punctuated: Bool,
        offset: Double,
        vadSplit: Bool,
        styleOverride: AsrTranscriptStyle? = nil
    ) async throws -> AsrTranscriptResult {
        guard supportsLanguage(lang) else {
            throw AsrError.Failed(kind: .unsupportedLanguage, detail: "Unsupported language: \(lang)")
        }
        let session = try openSession(dataDir)
        let style: AsrTranscriptStyle = styleOverride ?? (cleanMode ? .clean : .verbatim)
        let langArg: String? = {
            let trimmed = lang.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.caseInsensitiveCompare("auto") == .orderedSame { return nil }
            return trimmed
        }()

        // Stream in 60 s slices so long audiobook spans never spike Swift/FFI PCM memory.
        let sliceSamples = Int(60.0 * Aligner.rate)
        var out: [HeardWord] = []
        var langVotes: [String: Int] = [:]
        for span in spans.sorted(by: { $0.t0 < $1.t0 }) {
            try Task.checkCancellation()
            let start = max(0, span.t0 - offset)
            let end = max(start, span.t1 - offset)
            guard end > start + 0.02 else { continue }

            let wave = try Aligner.Wave(url, from: start)
            let stop = Int((end * Aligner.rate).rounded(.up))
            var cursor = Int((start * Aligner.rate).rounded(.down))

            while cursor < stop {
                try Task.checkCancellation()
                let wantEnd = min(stop, cursor + sliceSamples)
                try wave.fill(to: wantEnd)
                let sliceEnd = min(wantEnd, wave.end)
                guard sliceEnd > cursor else { break }
                let pcm = wave.copy(cursor, sliceEnd)
                let sliceOffset = offset + Double(cursor) / Aligner.rate

                let detailed: AsrTranscriptResult = try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    return try session.transcribeSamplesDetailed(
                        samples: pcm,
                        sampleRate: UInt32(Aligner.rate),
                        language: langArg,
                        style: style,
                        offsetSec: sliceOffset,
                        wordTimestamps: true,
                        vadSplit: vadSplit
                    )
                } onCancel: {
                    session.cancel()
                }
                if let det = detailed.detectedLanguage, !det.isEmpty {
                    langVotes[det, default: 0] += max(1, detailed.words.count)
                }

                if punctuated {
                    out.append(contentsOf: detailed.words)
                } else {
                    for w in detailed.words {
                        let stripped = w.text.trimmingCharacters(in: .punctuationCharacters)
                        if !stripped.isEmpty {
                            out.append(HeardWord(text: stripped, t0: w.t0, t1: w.t1))
                        }
                    }
                }

                cursor = sliceEnd
                wave.drop(before: cursor)
                if sliceEnd < wantEnd { break }
            }
        }
        let dominantLang = langVotes.max(by: { $0.value < $1.value })?.key ?? langArg
        return AsrTranscriptResult(words: out, detectedLanguage: dominantLang)
    }

    @concurrent
    static func transcribeFile(
        _ dataDir: URL,
        url: URL,
        spans: [AudioSpan],
        lang: String,
        punctuated: Bool,
        offset: Double,
        vadSplit: Bool,
        styleOverride: AsrTranscriptStyle? = nil
    ) async throws -> [HeardWord] {
        try await transcribeFileDetailed(
            dataDir,
            url: url,
            spans: spans,
            lang: lang,
            punctuated: punctuated,
            offset: offset,
            vadSplit: vadSplit,
            styleOverride: styleOverride
        ).words
    }
}

/// `Cohere Transcribe 2.0 Nano` 离线识别模型下载与状态管理。
@MainActor @Observable
final class CohereDownload {
    static let shared = CohereDownload()

    enum Phase: Equatable {
        case unsupported
        case idle
        case downloading(Double)
        case ready
        case failed
    }

    private(set) var nanoPhase: Phase = CohereListener.deviceUnsupported ? .unsupported : .idle
    private(set) var fullPhase: Phase = CohereListener.deviceUnsupported ? .unsupported : .idle
    private(set) var activeTier: AsrModelTier = CohereListener.modelTier
    private(set) var vadPhase: Phase = CohereListener.deviceUnsupported ? .unsupported : .idle
    private(set) var diarizePhase: Phase = CohereListener.deviceUnsupported ? .unsupported : .idle
    private(set) var activeBackend: String? = CohereListener.cachedBackend
    private(set) var runtimeAvailable: Bool = CohereListener.cachedRuntimeAvailable() ?? !CohereListener.deviceUnsupported
    @ObservationIgnored private var tierTasks: [AsrModelTier: Task<Void, Never>] = [:]
    @ObservationIgnored private var vadTask: Task<Void, Never>?
    @ObservationIgnored private var diarizeTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var readyToken: NSObjectProtocol?

    var phase: Phase {
        phase(for: activeTier)
    }

    func phase(for tier: AsrModelTier) -> Phase {
        switch tier {
        case .nano: nanoPhase
        case .full: fullPhase
        }
    }

    private func setPhase(_ next: Phase, for tier: AsrModelTier) {
        switch tier {
        case .nano: nanoPhase = next
        case .full: fullPhase = next
        }
    }

    private init() {
        refresh()
        readyToken = NotificationCenter.default.addObserver(
            forName: CohereListener.ready,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    func refresh() {
        activeBackend = CohereListener.cachedBackend
        activeTier = CohereListener.modelTier
        if CohereListener.deviceUnsupported {
            runtimeAvailable = false
            nanoPhase = .unsupported
            fullPhase = .unsupported
            vadPhase = .unsupported
            diarizePhase = .unsupported
            return
        }
        if let cached = CohereListener.cachedRuntimeAvailable() {
            runtimeAvailable = cached
        }
        let dataDir = LiveVoiceModel.context?.dataDir
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            let snap = await Self.probeStatusOffMain(dataDir: dataDir)
            guard !Task.isCancelled, let self else { return }
            self.runtimeAvailable = snap.runtimeOK
            self.activeBackend = CohereListener.cachedBackend
            guard dataDir != nil else { return }
            if case .downloading = self.nanoPhase { } else {
                self.nanoPhase = snap.nanoInstalled ? .ready : .idle
            }
            if case .downloading = self.fullPhase { } else {
                self.fullPhase = snap.fullInstalled ? .ready : .idle
            }
            if case .downloading = self.vadPhase { } else {
                self.vadPhase = snap.vadInstalled ? .ready : .idle
            }
            if case .downloading = self.diarizePhase { } else {
                self.diarizePhase = snap.diarizeInstalled ? .ready : .idle
            }
        }
    }

    private struct StatusSnapshot: Sendable {
        let runtimeOK: Bool
        let nanoInstalled: Bool
        let fullInstalled: Bool
        let vadInstalled: Bool
        let diarizeInstalled: Bool
    }

    @concurrent private static func probeStatusOffMain(dataDir: URL?) async -> StatusSnapshot {
        let runtimeOK = CohereListener.runtimeAvailable()
        guard let dataDir else {
            return StatusSnapshot(runtimeOK: runtimeOK, nanoInstalled: false, fullInstalled: false, vadInstalled: false, diarizeInstalled: false)
        }
        return StatusSnapshot(
            runtimeOK: runtimeOK,
            nanoInstalled: CohereListener.installed(dataDir, tier: .nano),
            fullInstalled: CohereListener.installed(dataDir, tier: .full),
            vadInstalled: CohereListener.vadInstalled(dataDir),
            diarizeInstalled: CohereListener.diarizeInstalled(dataDir)
        )
    }

    func start(tier: AsrModelTier? = nil) {
        guard !CohereListener.deviceUnsupported, let ctx = LiveVoiceModel.context else { return }
        let dataDir = ctx.dataDir
        let chosen = tier ?? CohereListener.modelTier
        activeTier = CohereListener.modelTier
        guard tierTasks[chosen] == nil else { return }
        if CohereListener.installed(dataDir, tier: chosen) {
            setPhase(.ready, for: chosen)
            return
        }
        setPhase(.downloading(0), for: chosen)
        let relay = ModelDownload.ProgressRelay { [weak self] frac in
            self?.setPhase(.downloading(frac), for: chosen)
        }
        tierTasks[chosen] = Task { [weak self] in
            defer { self?.tierTasks[chosen] = nil }
            do {
                try await CohereListener.ensure(dataDir, tier: chosen) { frac in
                    relay.send(frac)
                }
                self?.setPhase(CohereListener.installed(dataDir, tier: chosen) ? .ready : .failed, for: chosen)
                self?.refresh()
            } catch is CancellationError {
                self?.setPhase(CohereListener.installed(dataDir, tier: chosen) ? .ready : .idle, for: chosen)
                self?.refresh()
            } catch {
                self?.setPhase(.failed, for: chosen)
            }
        }
    }

    func startVad() {
        guard !CohereListener.deviceUnsupported, vadTask == nil, let ctx = LiveVoiceModel.context else { return }
        let dataDir = ctx.dataDir
        if CohereListener.vadInstalled(dataDir) {
            vadPhase = .ready
            return
        }
        vadPhase = .downloading(0)
        let relay = ModelDownload.ProgressRelay { [weak self] frac in
            self?.vadPhase = .downloading(frac)
        }
        vadTask = Task { [weak self] in
            defer { self?.vadTask = nil }
            do {
                try await CohereListener.ensureVad(dataDir) { frac in
                    relay.send(frac)
                }
                self?.vadPhase = CohereListener.vadInstalled(dataDir) ? .ready : .failed
            } catch is CancellationError {
                self?.vadPhase = CohereListener.vadInstalled(dataDir) ? .ready : .idle
            } catch {
                self?.vadPhase = .failed
            }
        }
    }

    func startDiarize() {
        guard !CohereListener.deviceUnsupported, diarizeTask == nil, let ctx = LiveVoiceModel.context else { return }
        let dataDir = ctx.dataDir
        if CohereListener.diarizeInstalled(dataDir) {
            diarizePhase = .ready
            return
        }
        diarizePhase = .downloading(0)
        let relay = ModelDownload.ProgressRelay { [weak self] frac in
            self?.diarizePhase = .downloading(frac)
        }
        diarizeTask = Task { [weak self] in
            defer { self?.diarizeTask = nil }
            do {
                try await CohereListener.ensureDiarize(dataDir) { frac in
                    relay.send(frac)
                }
                self?.diarizePhase = CohereListener.diarizeInstalled(dataDir) ? .ready : .failed
            } catch is CancellationError {
                self?.diarizePhase = CohereListener.diarizeInstalled(dataDir) ? .ready : .idle
            } catch {
                self?.diarizePhase = .failed
            }
        }
    }

    func cancel(tier: AsrModelTier? = nil) {
        let targets: [AsrModelTier] = tier.map { [$0] } ?? AsrModelTier.allCases
        for t in targets {
            tierTasks[t]?.cancel()
            tierTasks[t] = nil
            if case .downloading = phase(for: t) {
                setPhase(.idle, for: t)
            }
        }
        CohereListener.cancelDownload(tier: tier)
        refresh()
    }

    func cancelVad() {
        vadTask?.cancel()
        vadTask = nil
        if case .downloading = vadPhase {
            vadPhase = .idle
        }
        CohereListener.cancelVadDownload()
        refresh()
    }

    func cancelDiarize() {
        diarizeTask?.cancel()
        diarizeTask = nil
        if case .downloading = diarizePhase {
            diarizePhase = .idle
        }
        CohereListener.cancelDiarizeDownload()
        refresh()
    }

    func remove(tier: AsrModelTier? = nil) {
        let targets: [AsrModelTier] = tier.map { [$0] } ?? AsrModelTier.allCases
        for t in targets {
            tierTasks[t]?.cancel()
            tierTasks[t] = nil
            setPhase(.idle, for: t)
        }
        if let ctx = LiveVoiceModel.context {
            CohereListener.deleteModel(ctx.dataDir, tier: tier)
        } else {
            CohereListener.cancelDownload(tier: tier)
        }
        activeBackend = nil
        refresh()
    }

    func removeVad() {
        vadTask?.cancel()
        vadTask = nil
        vadPhase = .idle
        if let ctx = LiveVoiceModel.context {
            CohereListener.deleteVad(ctx.dataDir)
        } else {
            CohereListener.cancelVadDownload()
        }
        refresh()
    }

    func removeDiarize() {
        diarizeTask?.cancel()
        diarizeTask = nil
        diarizePhase = .idle
        if let ctx = LiveVoiceModel.context {
            CohereListener.deleteDiarize(ctx.dataDir)
        } else {
            CohereListener.cancelDiarizeDownload()
        }
        refresh()
    }
}
