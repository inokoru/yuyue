import AVFoundation
import Observation

/// Notifies SwiftUI views once background `AVSpeechSynthesisVoice.speechVoices()` loading finishes,
/// so views never stall the main thread enumerating system voices.
@MainActor @Observable
final class SystemVoiceCatalog {
    static let shared = SystemVoiceCatalog()
    private(set) var version = 0

    func markUpdated() {
        version &+= 1
    }
}

/// A voice that comes with the system. AVSpeechSynthesizer renders it into buffers instead of
/// playing it, so it plays through the same player as every other voice.
nonisolated final class SystemVoice: Voice, Sendable {
    let id: String
    let name: String
    /// The voice's own language tag, such as zh-CN.
    let language: String
    let quality: AVSpeechSynthesisVoiceQuality
    let gender: AVSpeechSynthesisVoiceGender

    /// One synthesizer renders for every system voice, one sentence at a time (the player
    /// waits for each sentence before asking for the next).
    private static let synthesizer = SynthesizerGate()

    init(_ voice: AVSpeechSynthesisVoice) {
        id = voice.identifier
        name = voice.name
        language = voice.language
        quality = voice.quality
        gender = voice.gender
    }

    var isOffline: Bool { true }

    func speaks(_ tag: String) -> Bool {
        SpokenLanguage.matches(language, tag)
    }

    func render(_ text: String, language: String) async throws -> Speech? {
        try Task.checkCancellation()
        // Text with nothing to pronounce never produces audio, or even the closing callback.
        guard text.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return nil }
        let collector = Collector()
        let token = UUID()
        let timeout = 20 + Double(text.count) * 0.3
        // A sentence that never finishes must not stall the book.
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            await Self.synthesizer.stopSpeaking(token: token)
            collector.finish()
        }
        defer { watchdog.cancel() }
        let voiceID = id
        let speech = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard collector.start(continuation) else { return }
                Task {
                    guard !collector.isFinished else { return }
                    await Self.synthesizer.write(token: token, text: text, voiceID: voiceID, collector: collector)
                }
            }
        } onCancel: {
            collector.cancel()
            Task { await Self.synthesizer.stopSpeaking(token: token) }
        }
        if !Task.isCancelled {
            await Self.synthesizer.finished(token: token)
        }
        try Task.checkCancellation()
        return speech
    }

    /// The system voices worth offering, best first within each language. Asking the system is
    /// slow (up to several seconds on a cold macOS/iOS launch), so UI callers on the main thread
    /// never block: if the cache is cold, we kick off `prewarm()` off the main thread and record an
    /// observation dependency on `SystemVoiceCatalog.shared.version` so views refresh automatically
    /// as soon as loading completes. Background callers load synchronously as before.
    static func all() -> [SystemVoice] {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                _ = SystemVoiceCatalog.shared.version
            }
        }
        if let hit = cached.withLock({ $0 }) {
            return hit
        }
        if Thread.isMainThread {
            watch()
            return []
        }
        let fresh = load()
        cached.withLock { if $0 == nil { $0 = fresh } }
        Task { @MainActor in SystemVoiceCatalog.shared.markUpdated() }
        return cached.withLock { $0 } ?? fresh
    }

    /// Returns cached voices without ever blocking, or `nil` if not loaded yet.
    static func cachedIfReady() -> [SystemVoice]? {
        cached.withLock { $0 }
    }

    /// O(1) direct lookup by voice identifier without enumerating all system voices.
    static func find(id: String) -> SystemVoice? {
        if let hit = cached.withLock({ $0 })?.first(where: { $0.id == id }) {
            return hit
        }
        guard !id.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: id) else { return nil }
        return SystemVoice(voice)
    }

    private static let cached = Mutex<[SystemVoice]?>(nil)
    private static let prewarming = Mutex<Bool>(false)
    nonisolated(unsafe) private static let voicesChanged: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: nil
    ) { _ in
        SystemVoice.cached.withLock { $0 = nil }
        Task { await SystemVoice.prewarm() }
    }

    /// Starts listening for voices being added or removed, and warms the cache off the main thread.
    static func watch() {
        _ = voicesChanged
        guard cached.withLock({ $0 == nil }) else { return }
        let shouldStart = prewarming.withLock { busy -> Bool in
            if busy { return false }
            busy = true
            return true
        }
        guard shouldStart else { return }
        Task { await prewarm() }
    }

    /// Loads `AVSpeechSynthesisVoice.speechVoices()` off the main thread so the first voice picker open doesn't stall.
    @concurrent static func prewarm() async {
        defer { prewarming.withLock { $0 = false } }
        guard cached.withLock({ $0 == nil }) else { return }
        let fresh = load()
        cached.withLock { if $0 == nil { $0 = fresh } }
        await MainActor.run {
            SystemVoiceCatalog.shared.markUpdated()
        }
    }

    private static func load() -> [SystemVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.voiceTraits.contains(.isPersonalVoice) }
            .sorted { a, b in
                a.language != b.language ? a.language < b.language : a.quality.rawValue > b.quality.rawValue
            }
            .map(SystemVoice.init)
    }

    /// The system voices that can read `tag`, best first, deduplicated by `id` across overlapping language prefixes.
    static func all(for tag: String) -> [SystemVoice] {
        let voices = all()
        var seen = Set<String>()
        var result: [SystemVoice] = []
        for language in SpokenLanguage.voiceLanguages(for: tag) {
            let prefix = language.lowercased()
            let matching = voices
                .filter { $0.language.lowercased().hasPrefix(prefix) }
                .sorted { $0.quality.rawValue > $1.quality.rawValue }
            for voice in matching where seen.insert(voice.id).inserted {
                result.append(voice)
            }
        }
        return result
    }

    /// Plays a few words straight through the system, for 试听.
    @MainActor static func preview(_ voice: SystemVoice, text: String) {
        Voices.claimPreviewAudio()
        #if os(iOS)
        Voices.activatePreviewSession()
        previewer.usesApplicationAudioSession = true
        #endif
        previewer.stopSpeaking(at: .immediate)
        let savedRate = Double(Previewer.savedRate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(identifier: voice.id)
        utterance.rate = Float(min(
            Double(AVSpeechUtteranceMaximumSpeechRate),
            max(
                Double(AVSpeechUtteranceMinimumSpeechRate),
                Double(AVSpeechUtteranceDefaultSpeechRate) * pow(savedRate, 0.55)
            )
        ))
        utterance.prefersAssistiveTechnologySettings = false
        // How long it will take isn't known ahead; a rough guess, as the reader does without timings.
        PreviewState.shared.began(voice.id, seconds: max(1.2, Double(text.count) * (voice.speaks("zh") ? 0.22 : 0.065) / savedRate))
        previewWatcher.id = voice.id
        previewer.delegate = previewWatcher
        previewer.speak(utterance)
    }

    @MainActor static func stopPreview() {
        previewer.stopSpeaking(at: .immediate)
    }

    @MainActor private static let previewer = AVSpeechSynthesizer()
    @MainActor private static let previewWatcher = PreviewWatcher()

    /// "增强" · "高级": how good the voice sounds, when it is better than the default.
    var qualityName: String? {
        switch quality {
        case .premium: String(localized: "高级")
        case .enhanced: String(localized: "增强")
        default: nil
        }
    }

    /// The best system voice for text in `tag`.
    static func best(for tag: String) -> SystemVoice? {
        let voices = all()
        for language in SpokenLanguage.voiceLanguages(for: tag) {
            let matching = voices.filter { $0.language.lowercased().hasPrefix(language.lowercased()) }
            if let best = matching.max(by: { $0.quality.rawValue < $1.quality.rawValue }) { return best }
        }
        if voices.isEmpty {
            // Fast O(1) fallback while the full voice catalog is warming off the main thread.
            for language in SpokenLanguage.voiceLanguages(for: tag) {
                if let direct = AVSpeechSynthesisVoice(language: language) {
                    return SystemVoice(direct)
                }
            }
        }
        return nil
    }
}

/// Tells `PreviewState` when a system 试听 is done.
private nonisolated final class PreviewWatcher: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    var id = ""

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { end() }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { end() }

    private func end() {
        let id = id
        Task { @MainActor in PreviewState.shared.ended(id) }
    }
}

/// Serializes `AVSpeechSynthesizer.write` and `stopSpeaking` off the main actor.
private actor SynthesizerGate {
    private var synthesizer = AVSpeechSynthesizer()
    private var activeToken: UUID?
    private weak var activeCollector: Collector?

    func write(token: UUID, text: String, voiceID: String, collector: Collector) {
        guard !collector.isFinished else { return }
        // If an earlier utterance was still in flight (e.g. cancelled right before this write entered
        // the actor), stop it on the old synthesizer and switch to a fresh instance so its async
        // teardown cannot abort or truncate the new utterance.
        if activeToken != nil {
            activeCollector?.cancel()
            synthesizer.stopSpeaking(at: .immediate)
            synthesizer = AVSpeechSynthesizer()
        }
        activeToken = token
        activeCollector = collector
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(identifier: voiceID)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.prefersAssistiveTechnologySettings = false
        synthesizer.write(utterance, toBufferCallback: Self.makeCallback(collector))
    }

    func stopSpeaking(token: UUID) {
        guard activeToken == token else { return }
        activeToken = nil
        activeCollector = nil
        synthesizer.stopSpeaking(at: .immediate)
        synthesizer = AVSpeechSynthesizer()
    }

    func finished(token: UUID) {
        guard activeToken == token else { return }
        activeToken = nil
        activeCollector = nil
    }

    private nonisolated static func makeCallback(_ collector: Collector) -> AVSpeechSynthesizer.BufferCallback {
        { buffer in collector.add(buffer) }
    }
}

/// Collects one sentence's buffers from the synthesizer's queue and hands them over once.
private nonisolated final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffers: [AVAudioPCMBuffer] = []
    private var continuation: CheckedContinuation<Speech?, Never>?
    private var finished = false

    var isFinished: Bool {
        lock.withLock { finished }
    }

    func start(_ continuation: CheckedContinuation<Speech?, Never>) -> Bool {
        let alreadyFinished = lock.withLock { () -> Bool in
            if finished { return true }
            self.continuation = continuation
            return false
        }
        if alreadyFinished {
            continuation.resume(returning: nil)
            return false
        }
        return true
    }

    func add(_ buffer: AVAudioBuffer) {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        // The last callback of an utterance carries an empty buffer.
        if pcm.frameLength == 0 { return finish() }
        lock.withLock {
            guard !finished else { return }
            buffers.append(pcm)
        }
    }

    func cancel() {
        let continuation = lock.withLock { () -> CheckedContinuation<Speech?, Never>? in
            guard !finished else { return nil }
            finished = true
            defer { self.continuation = nil; self.buffers = [] }
            return self.continuation
        }
        continuation?.resume(returning: nil)
    }

    func finish() {
        let (continuation, buffers) = lock.withLock { () -> (CheckedContinuation<Speech?, Never>?, [AVAudioPCMBuffer]) in
            guard !finished else { return (nil, []) }
            finished = true
            defer { self.continuation = nil; self.buffers = [] }
            return (self.continuation, self.buffers)
        }
        continuation?.resume(returning: Speech.make(from: buffers))
    }
}

extension SystemVoice {
    /// 系统自带 · 中文 / 粤语 / 英语: the line under its name in the voice lists.
    var listLine: String {
        let t = language.lowercased()
        let lang: String = if t.hasPrefix("zh-hk") || t.hasPrefix("yue") {
            String(localized: "粤语")
        } else if t.hasPrefix("zh-tw") {
            String(localized: "繁体中文")
        } else if t.hasPrefix("zh") {
            String(localized: "中文")
        } else {
            Locale.current.localizedString(forIdentifier: language) ?? language
        }
        return String(localized: "系统自带 · \(lang)")
    }
}
