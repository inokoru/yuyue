@preconcurrency import AVFoundation
import os
import YuyueCore

/// Structured + natural-language acting context passed from `CastPlaySegment` straight to TTS engines.
nonisolated struct VoiceActing: Sendable, Hashable {
    var direction: String = ""
    var mood: CastMood = .neutral
    var utteranceKind: UtteranceKind = .dialogue
    var voicePersona: String = ""
    var prevContext: String? = nil

    var isFlat: Bool {
        direction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && mood == .neutral
            && utteranceKind == .dialogue
            && voicePersona.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Something that reads a sentence aloud: the system voices and the cloud ones. Every voice
/// hands its audio to the same `Player`, which plays it, shows it on the lock screen and tells
/// the reader how long each sentence takes.
protocol Voice: Sendable {
    var id: String { get }
    var name: String { get }
    /// "高级", or the cloud it comes from: said after the name.
    var qualityName: String? { get }
    /// Made on the device, without the network.
    var isOffline: Bool { get }
    /// Whether the voice can read text in `language` (a BCP 47 tag such as zh-Hans).
    func speaks(_ language: String) -> Bool
    /// The sentence as audio in `Speech.format`; nil when there is nothing to say.
    func render(_ text: String, language: String) async throws -> Speech?
    /// Renders with optional structured + natural-language acting direction (defaults to plain `render`).
    func render(_ text: String, language: String, acting: VoiceActing?) async throws -> Speech?
}

extension Voice {
    func render(_ text: String, language: String, acting: VoiceActing?) async throws -> Speech? {
        try await render(text, language: language)
    }
}

/// One rendered sentence.
nonisolated final class Speech: @unchecked Sendable {
    /// Every voice renders to this format, so the player never needs reconnecting.
    static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!

    /// Immutable once made; the player only reads it.
    let buffer: AVAudioPCMBuffer

    init(buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    var seconds: Double { Double(buffer.frameLength) / buffer.format.sampleRate }

    /// Shortens long, quiet tails from synthesized voices before the sentence enters playback.
    func trimmingExcessTrailingSilence() -> Speech {
        let frames = Int(buffer.frameLength)
        let rate = buffer.format.sampleRate
        let maximumTail = Int(rate * 0.35)
        guard frames > maximumTail, buffer.format.channelCount == 1,
              let samples = buffer.floatChannelData?.pointee else { return self }

        let pcm = UnsafeBufferPointer(start: samples, count: frames)
        // About −54 dBFS. Keep a margin for quiet final consonants and natural pauses.
        guard let lastAudible = pcm.lastIndex(where: { abs($0) >= 0.002 }),
              frames - lastAudible - 1 > maximumTail else { return self }
        let length = AVAudioFrameCount(lastAudible + 1 + Int(rate * 0.15))
        guard let shortened = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: length),
              let destination = shortened.floatChannelData?.pointee else { return self }
        shortened.frameLength = length
        withExtendedLifetime(buffer) {
            destination.update(from: samples, count: Int(length))
        }
        return Speech(buffer: shortened)
    }

    /// Joins a voice's buffers and converts them to `format`.
    static func make(from buffers: [AVAudioPCMBuffer]) -> Speech? {
        guard let first = buffers.first else { return nil }
        let frames = buffers.reduce(0) { $0 + Int($1.frameLength) }
        guard frames > 0, let converter = AVAudioConverter(from: first.format, to: format) else { return nil }
        let ratio = format.sampleRate / first.format.sampleRate
        let capacity = AVAudioFrameCount((Double(frames) * ratio).rounded(.up)) + 4096
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        let next = OSAllocatedUnfairLock(initialState: 0)
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            let index = next.withLock { current -> Int? in
                guard current < buffers.count else { return nil }
                defer { current += 1 }
                return current
            }
            guard let index else {
                inputStatus.pointee = .endOfStream
                return nil
            }
            inputStatus.pointee = .haveData
            return buffers[index]
        }
        guard status != .error, out.frameLength > 0 else { return nil }
        return Speech(buffer: out)
    }
}

/// Book languages are BCP 47 tags (zh-Hans, zh-Hant, en, …); voices use regional ones (zh-CN, en-US).
nonisolated enum SpokenLanguage {
    /// The voice languages that can read `tag`, best first.
    static func voiceLanguages(for tag: String) -> [String] {
        let t = tag.replacingOccurrences(of: "_", with: "-").lowercased()
        if t == "yue" || t.hasPrefix("zh-hk") || t.hasPrefix("zh-mo") || t.hasPrefix("zh-yue") { return ["zh-HK", "zh-TW", "zh-CN"] }
        if t.hasPrefix("zh-hant") || t.hasPrefix("zh-tw") { return ["zh-TW", "zh-HK", "zh-CN"] }
        if t == "zh" || t.hasPrefix("zh-") || t == "cmn" || t.hasPrefix("cmn-") { return ["zh-CN", "zh-TW", "zh-HK"] }
        if t.hasPrefix("en-gb") { return ["en-GB", "en-US", "en"] }
        if t == "en" || t.hasPrefix("en-") { return ["en-US", "en-GB", "en"] }
        return [String(t.split(separator: "-").first ?? "")]
    }

    /// Whether a voice for `voiceLanguage` (zh-CN) can read text in `tag` (zh-Hans).
    static func matches(_ voiceLanguage: String, _ tag: String) -> Bool {
        let v = voiceLanguage.replacingOccurrences(of: "_", with: "-").lowercased()
        if voiceLanguages(for: tag).contains(where: { v.hasPrefix($0.lowercased()) }) {
            return true
        }
        let t = tag.replacingOccurrences(of: "_", with: "-").lowercased()
        return (t == "zh" || t.hasPrefix("zh-") || t == "cmn" || t.hasPrefix("cmn-") || t == "yue") &&
            (v == "yue" || v.hasPrefix("yue-"))
    }
}

/// Every voice to choose from, grouped into 推荐 · 我的 · 云端 · 系统自带.
enum Voices {
    enum RecommendedState {
        case unsupported
        case needsDownload
        case ready([any Voice])
    }

    struct Catalog {
        /// nil when the language has no built-in neural voices (e.g. Japanese).
        var recommended: RecommendedState?
        var clones: [ClonedEntry]
        var bookCards: [CardVoice]
        var cloud: [CloudVoice]
        var system: [SystemVoice]
    }

    static func catalog(for tag: String, bookID: String? = nil, allLanguages: Bool = false) -> Catalog {
        let recommended: RecommendedState?
        var readyList: [any Voice] = []
        if allLanguages {
            if MiliModel.isInstalled {
                readyList += MiliModel.allSpeakers().map { MiliVoice(spec: $0) }
            }
            if let activeTier = PokkaModel.activeTier {
                readyList += PokkaModel.allSpeakers(tier: activeTier).map { PokkaVoice(spec: $0) }
            }
            if NeuTtsModel.isReadyToSpeak {
                readyList += NeuTtsModel.allSpeakers().map { NeuTtsVoice(spec: $0) }
            }
            if KokoroModel.isInstalled {
                readyList += KokoroModel.builtinVoices(for: "zh")
                readyList += KokoroModel.builtinVoices(for: "en")
            }
        } else {
            if MiliModel.isInstalled, MiliModel.supportsLanguage(tag) {
                readyList += MiliModel.builtinVoices(for: tag)
            }
            if let activeTier = PokkaModel.activeTier, PokkaModel.supportsLanguage(tag, tier: activeTier) {
                readyList += PokkaModel.builtinVoices(for: tag, tier: activeTier)
            }
            if NeuTtsModel.isReadyToSpeak, NeuTtsModel.supportsLanguage(tag) {
                readyList += NeuTtsModel.builtinVoices(for: tag)
            }
            if KokoroModel.isInstalled, CardVoice.supportsLanguage(tag) {
                readyList += KokoroModel.builtinVoices(for: tag)
            }
        }
        if !readyList.isEmpty {
            recommended = .ready(readyList)
        } else if !allLanguages && !MiliModel.supportsLanguage(tag) && !CardVoice.supportsLanguage(tag) && !NeuTtsModel.supportsLanguage(tag) && !PokkaModel.supportsLanguage(tag) {
            recommended = nil
        } else if MiliModel.deviceUnsupported && KokoroModel.deviceUnsupported && NeuTtsModel.deviceUnsupported && PokkaModel.deviceUnsupported {
            recommended = .unsupported
        } else {
            recommended = .needsDownload
        }

        let clones = ClonedVoices.entries()
        let bookCards: [CardVoice] = []
        return Catalog(
            recommended: recommended.map { state in
                if case .ready(let list) = state { return .ready(unique(list)) }
                return state
            },
            clones: clones,
            bookCards: unique(bookCards),
            cloud: unique(allLanguages ? CloudVoice.all() : CloudVoice.all().filter { $0.speaks(tag) }),
            system: allLanguages ? SystemVoice.all() : SystemVoice.all(for: tag)
        )
    }

    static func unique(_ voices: [any Voice]) -> [any Voice] {
        var seen = Set<String>()
        return voices.filter { seen.insert($0.id).inserted }
    }

    static func unique<V: Voice>(_ voices: [V]) -> [V] {
        var seen = Set<String>()
        return voices.filter { seen.insert($0.id).inserted }
    }

    static func all(for tag: String) -> [any Voice] {
        all(for: tag, bookID: nil)
    }

    static func all(for tag: String, bookID: String?) -> [any Voice] {
        let cat = catalog(for: tag, bookID: bookID)
        var out: [any Voice] = []
        if case let .ready(cards) = cat.recommended {
            out += cards
        }
        for entry in cat.clones where entry.isPlayable {
            if let v = ClonedVoices.resolveVoice(entry.id, bookID: bookID), v.speaks(tag) {
                out.append(v)
            }
        }
        out += cat.bookCards.filter { $0.speaks(tag) }
        out += cat.cloud
        out += cat.system
        return unique(out)
    }

    static func find(_ id: String) -> (any Voice)? {
        find(id, bookID: nil)
    }

    static func find(_ id: String, bookID: String?) -> (any Voice)? {
        if id.hasPrefix("mili.") {
            return MiliModel.find(id)
        }
        if id.hasPrefix("pokka.") {
            return PokkaModel.find(id)
        }
        if id.hasPrefix("neutts.") {
            return NeuTtsModel.find(id)
        }
        if id.hasPrefix("kokoro.") {
            return KokoroModel.find(id)
        }
        if id.hasPrefix("card.") {
            guard let ctx = LiveVoiceModel.context else { return nil }
            LiveVoiceModel.register(ctx.core, ctx.dataDir)
            if let card = ctx.core.cardFind(bookId: bookID, id: id) {
                return CardVoice(card: card, bookID: bookID)
            }
            if bookID == nil, id.hasPrefix("card.d."), let books = try? ctx.core.books() {
                for b in books {
                    if let card = ctx.core.cardFind(bookId: b.id, id: id) {
                        return CardVoice(card: card, bookID: b.id)
                    }
                }
            }
            return nil
        }
        if id.hasPrefix("cloned.") { return ClonedVoices.resolveVoice(id, bookID: bookID) }
        if id.hasPrefix("cloud.") { return CloudVoice.all().first(where: { $0.id == id }) }
        return SystemVoice.find(id: id)
    }

    /// "名字 · 高级"
    static func title(_ v: any Voice) -> String {
        [v.name, v.qualityName].compactMap { $0 }.joined(separator: " · ")
    }

    nonisolated static func sampleText(_ language: String) -> String {
        let lower = language.lowercased()
        if lower.hasPrefix("en") {
            return "The morning rain had just stopped, so we walked slowly along the quiet river bank."
        }
        if lower.hasPrefix("ja") {
            return "今朝の雨がちょうど止んだので、静かな川沿いをゆっくり歩きました。"
        }
        if lower.hasPrefix("ko") {
            return "아침 비가 막 그쳐서 조용한 강가를 따라 천천히 걸었습니다."
        }
        if lower.hasPrefix("fr") {
            return "La pluie du matin venait de cesser, alors nous avons marché lentement le long de la rivière."
        }
        if lower.hasPrefix("de") {
            return "Der Morgenregen hatte gerade aufgehört, also gingen wir langsam am ruhigen Flussufer entlang."
        }
        if lower.hasPrefix("es") {
            return "La lluvia de la mañana acababa de parar, así que caminamos despacio junto al río."
        }
        if lower.hasPrefix("it") {
            return "La pioggia del mattino era appena cessata, così abbiamo camminato lentamente lungo il fiume."
        }
        if lower.hasPrefix("pt") {
            return "A chuva da manhã tinha acabado de parar, então caminhamos devagar pela margem do rio."
        }
        if lower.hasPrefix("ru") {
            return "Утренний дождь только что закончился, и мы неспешно пошли вдоль тихого берега реки."
        }
        return "今天早上下了一场小雨，我们沿着河边慢慢走回家。"
    }

    #if os(iOS)
    /// Configures and activates the audio session so 试听 plays even with the hardware mute switch on.
    @MainActor static func activatePreviewSession() {
        let session = AVAudioSession.sharedInstance()
        let opts: AVAudioSession.CategoryOptions = AudioMixPrefs.mixWithOthers ? [.mixWithOthers] : []
        if (try? session.setCategory(.playback, mode: .spokenAudio, policy: .default, options: opts)) == nil {
            try? session.setCategory(.playback, mode: .default, policy: .default, options: opts)
        }
        try? session.setActive(true)
    }
    #endif

    nonisolated final class PreviewAudioOwner: Sendable {}

    /// Token posted with `.yyAudioClaimed` by voice 试听 so `Voices` ignores its own claim
    /// while stopping active previews when another player claims audio.
    nonisolated static let previewAudioOwner = PreviewAudioOwner()

    @MainActor private static let audioClaimObserver: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: .yyAudioClaimed, object: nil, queue: .main
    ) { note in
        let isOther = (note.object as AnyObject?) !== Voices.previewAudioOwner
        MainActor.assumeIsolated {
            guard isOther else { return }
            Voices.stopPreview()
        }
    }

    @MainActor static func claimPreviewAudio() {
        _ = audioClaimObserver
        NotificationCenter.default.post(name: .yyAudioClaimed, object: previewAudioOwner)
    }

    /// 试听: system voices speak straight away; a cloud voice is fetched, then played.
    @MainActor static func preview(
        _ voice: any Voice,
        text: String,
        language: String? = nil,
        acting: VoiceActing? = nil,
        onFinished: (@MainActor () -> Void)? = nil,
        failed: @escaping (String) -> Void = { _ in }
    ) {
        previewing?.cancel()
        if let v = voice as? SystemVoice {
            Previewer.shared.stop()
            return SystemVoice.preview(v, text: text)
        }
        claimPreviewAudio()
        SystemVoice.stopPreview()
        PreviewState.shared.began(voice.id, seconds: nil)
        let lang = language
            ?? (voice as? CloudVoice)?.language
            ?? (voice as? MiliVoice)?.spec.lang
            ?? (voice as? PokkaVoice)?.spec.lang
            ?? (voice as? PokkaClonedVoice)?.voiceLang
            ?? (voice as? NeuTtsVoice)?.spec.lang
            ?? (voice as? NeuTtsClonedVoice)?.voiceLang
            ?? (voice as? KokoroVoice)?.speaker.lang
            ?? ""
        previewing = Task {
            do {
                guard let speech = try await voice.render(text, language: lang, acting: acting), !Task.isCancelled else {
                    PreviewState.shared.ended(voice.id)
                    onFinished?()
                    return
                }
                Previewer.shared.play(speech, id: voice.id, onFinished: onFinished)
            } catch is CancellationError {
                // Pointed at another row, or stopped: not a failure.
                PreviewState.shared.ended(voice.id)
                onFinished?()
            } catch {
                PreviewState.shared.ended(voice.id)
                guard !Task.isCancelled else {
                    onFinished?()
                    return
                }
                let msg = Library.userMessage(for: error, fallback: String(localized: "试听失败，请重试或切换其他声音"))
                PreviewState.shared.failed(voice.id, message: msg)
                failed(msg)
            }
        }
    }

    /// Stops whatever 试听 is saying.
    @MainActor static func stopPreview() {
        previewing?.cancel()
        SystemVoice.stopPreview()
        Previewer.shared.stop()
        PreviewState.shared.ended(nil)
    }

    @MainActor private static var previewing: Task<Void, Never>?
}

/// Which voice 试听 is saying something with, and how far through it is: for the voice the page
/// shows as playing. `progress` is nil while a cloud voice is still being fetched.
@MainActor @Observable
final class PreviewState {
    static let shared = PreviewState()

    private(set) var voiceID: String?
    private(set) var started: Date?
    /// How long the sentence takes; nil until it's known (a system voice says it as it goes).
    private(set) var seconds: Double?
    /// The last 试听 that didn't come out: said quietly where it was tried, never as a dialog.
    private(set) var failedID: String?
    private(set) var failedMessage: String?

    func began(_ id: String, seconds: Double?) {
        failedID = nil
        failedMessage = nil
        voiceID = id
        started = seconds == nil ? nil : .now
        self.seconds = seconds
    }

    /// Known only once it starts sounding.
    func sounding(_ id: String, seconds: Double) {
        guard voiceID == id else { return }
        started = .now
        self.seconds = seconds
    }

    func failed(_ id: String, message: String? = nil) {
        failedID = id
        failedMessage = message
    }

    /// nil: whatever is playing; otherwise only if it's still that one.
    func ended(_ id: String?) {
        guard id == nil || voiceID == id else { return }
        voiceID = nil
        started = nil
        seconds = nil
    }

    /// 0…1 at `date`, or nil while it hasn't started sounding.
    func progress(at date: Date) -> Double? {
        guard let started, let seconds, seconds > 0 else { return nil }
        return min(1, date.timeIntervalSince(started) / seconds)
    }
}

/// Plays one rendered sentence, for 试听 with a cloud or offline voice.
@MainActor final class Previewer {
    static let shared = Previewer()
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let speed = AVAudioUnitTimePitch()

    init() {
        engine.attach(node)
        engine.attach(speed)
        engine.connect(node, to: speed, format: Speech.format)
        engine.connect(speed, to: engine.mainMixerNode, format: Speech.format)
    }

    static var savedRate: Float {
        let raw = UserDefaults.standard.double(forKey: "player.rate")
        let effective = raw > 0 ? raw : 1.0
        return Float(min(3.0, max(0.5, effective)))
    }

    func setRate(_ rate: Float) {
        speed.rate = min(3.0, max(0.5, rate))
    }

    func play(_ speech: Speech, id: String, onFinished: (@MainActor () -> Void)? = nil) {
        #if os(iOS)
        Voices.activatePreviewSession()
        #endif
        node.stop()
        let activeRate = Self.savedRate
        speed.rate = activeRate
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                engine.stop()
                engine.reset()
                engine.connect(node, to: speed, format: Speech.format)
                engine.connect(speed, to: engine.mainMixerNode, format: Speech.format)
                speed.rate = activeRate
                try? engine.start()
            }
        }
        generation += 1
        let mine = generation
        node.scheduleBuffer(speech.buffer, completionCallbackType: .dataPlayedBack) { _ in
            Task { @MainActor in
                guard Previewer.shared.generation == mine else { return }
                PreviewState.shared.ended(id)
                onFinished?()
            }
        }
        node.play()
        PreviewState.shared.sounding(id, seconds: speech.seconds / Double(activeRate))
    }

    func stop() {
        generation += 1
        node.stop()
    }

    /// Bumped for every sentence, so a stopped one's callback doesn't end the next.
    private var generation = 0
}
