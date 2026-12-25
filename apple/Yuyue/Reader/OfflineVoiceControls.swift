@preconcurrency import AVFoundation
import Speech
import SwiftUI
import YuyueCore

/// 离线语音听写按钮（Clean 纯净模式）：用于「写想法」与「书伴提问」输入框，
/// 录音结束后自动用本机 Cohere 2.0（Clean 去除“嗯、啊”与重复）或系统听写转为书面文字插入。
struct OfflineVoiceMicButton: View {
    var dataDir: URL? = nil
    var language: String = "auto"
    var compact: Bool = false
    var onInsert: (String) -> Void

    @State private var recorder = SampleRecorder()
    @State private var processing = false
    @State private var hint: String?
    @State private var hintTask: Task<Void, Never>?

    private func showHint(_ message: String) {
        hint = message
        hintTask?.cancel()
        hintTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled else { return }
            if hint == message { hint = nil }
        }
    }

    var body: some View {
        Button {
            toggle()
        } label: {
            Group {
                if processing || recorder.starting {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: recorder.recording ? "stop.fill" : "mic.fill")
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                        .foregroundStyle(recorder.recording ? Color.white : YYColor.t2)
                }
            }
            .frame(width: compact ? 28 : 30, height: compact ? 28 : 30)
            .background(
                recorder.recording ? YYColor.danger : (compact ? Color.clear : YYColor.inset),
                in: RoundedRectangle(cornerRadius: compact ? 9 : 15, style: .continuous)
            )
            .overlay {
                if recorder.recording {
                    RoundedRectangle(cornerRadius: compact ? 9 : 15, style: .continuous)
                        .strokeBorder(YYColor.danger.opacity(0.4), lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(YYPressStyle(scale: 0.92))
        .disabled(processing || recorder.starting)
        .help(hint ?? (recorder.recording ? String(localized: "点击停止并转为文字") : String(localized: "离线语音输入（自动去除口头禅）")))
        .accessibilityLabel(recorder.recording ? String(localized: "停止语音输入") : String(localized: "语音输入"))
        #if os(iOS)
        .popover(
            isPresented: Binding(
                get: { hint != nil },
                set: { if !$0 { hint = nil } }
            ),
            arrowEdge: .bottom
        ) {
            if let hint {
                Text(hint)
                    .font(YYUI.font(11.5))
                    .foregroundStyle(YYColor.t1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .fixedSize(horizontal: false, vertical: true)
                    .presentationCompactAdaptation(.popover)
            }
        }
        #endif
        .onDisappear {
            hintTask?.cancel()
            hintTask = nil
            if recorder.recording || recorder.starting {
                let rec = recorder
                Task { await rec.discardAsync() }
            }
        }
    }

    private func toggle() {
        guard !processing, !recorder.starting else { return }
        if recorder.recording {
            finish()
            return
        }
        hint = nil
        hintTask?.cancel()
        Task {
            guard await SampleRecorder.allowed() else {
                #if os(macOS)
                showHint(String(localized: "请在「系统设置」中允许语阅使用麦克风"))
                #else
                showHint(String(localized: "请在「设置」中允许语阅使用麦克风"))
                #endif
                return
            }
            recorder.onSilenceStop = { finish() }
            if !(await recorder.startAsync()) {
                showHint(String(localized: "麦克风启动失败"))
            }
        }
    }

    private func finish() {
        guard recorder.recording else { return }
        processing = true
        let recordedSeconds = recorder.seconds
        let lang = CohereListener.normalizeRequestLanguage(language)
        let dir = dataDir ?? LiveVoiceModel.context?.dataDir
        Task {
            guard let wav = await recorder.stopAsync() else {
                processing = false
                return
            }
            defer {
                try? FileManager.default.removeItem(at: wav)
                processing = false
            }
            var recognized = ""
            var attemptedCohere = false
            if let dir,
               CohereListener.shouldUse(dataDir: dir, lang: lang),
               let decoded = await Task.detached(priority: .userInitiated, operation: { ClonedVoices.decodeAudioFile(wav) }).value {
                attemptedCohere = true
                if let res = try? await CohereListener.transcribeBuffer(
                    dir,
                    samples: decoded.samples,
                    sampleRate: decoded.rate,
                    lang: lang,
                    styleOverride: .clean,
                    wordTimestamps: false,
                    vadSplit: true
                ) {
                    let unspaced = (res.detectedLanguage == "zh" || res.detectedLanguage == "ja" || lang == "zh" || lang == "ja")
                    recognized = res.words.map(\.text).joined(separator: unspaced ? "" : " ")
                }
            }
            if recognized.isEmpty {
                let dur = max(1.0, recordedSeconds)
                let res = await Transcriber.words(
                    url: wav,
                    spans: [AudioSpan(t0: 0, t1: dur + 0.5)],
                    lang: lang == "auto" ? "zh" : lang,
                    offset: 0,
                    punctuated: true,
                    allowPrompt: true,
                    dataDir: dir,
                    vadSplit: true,
                    allowCohere: !attemptedCohere
                )
                if case let .transcribe(words) = res {
                    let unspaced = (lang == "zh" || lang == "ja" || lang == "yue" || lang == "auto")
                    recognized = words.map(\.text).joined(separator: unspaced ? "" : " ")
                }
            }
            let clean = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                onInsert(clean)
            } else {
                showHint(String(localized: "未识别到清晰人声，请重试"))
            }
        }
    }
}

// MARK: - Unified Shadowing Practice Sheet (专注练习页)

/// Central entry-point switch for the oral shadowing UI.
enum ShadowingFeature {
    static let enabled = true
}

enum ShadowingPracticeMode: Equatable {
    case word
    case phrase
    case para
    case stream
}

struct ShadowingPracticeItem: Identifiable, Equatable {
    let id: String
    let text: String
    let durationSec: Double?
    let subtitle: String?
    let translation: String?

    init(id: String, text: String, durationSec: Double? = nil, subtitle: String? = nil, translation: String? = nil) {
        self.id = id
        self.text = text
        self.durationSec = durationSec
        self.subtitle = subtitle
        self.translation = translation
    }
}

struct ShadowingWordInfo: Equatable {
    let phonetic: String?
    let meaning: String?
}

struct ShadowingPracticeRequest: Identifiable {
    let id = UUID()
    let mode: ShadowingPracticeMode
    let items: [ShadowingPracticeItem]
    let initialIndex: Int
    let fullText: String
    let contextSentence: String?
    let initialWordInfo: ShadowingWordInfo?
    let language: String
    let dataDir: URL?
    let onPlayOriginal: @MainActor (_ item: ShadowingPracticeItem, _ rate: Float, _ isWordDrill: Bool, _ onProgress: @escaping ShadowingProgress, _ onFinish: @escaping @MainActor (Bool) -> Void) -> Void
    let onStopOriginal: @MainActor () -> Void
    let onLookupWord: (@MainActor (_ word: String) -> ShadowingWordInfo?)?
    let isWordSaved: (@MainActor (_ word: String) -> Bool)?
    let onToggleVocab: (@MainActor (_ word: String, _ info: ShadowingWordInfo?, _ context: String?, _ save: Bool) -> Bool)?

    @MainActor
    static func forBookStream(model: ReaderModel, speaker: ShadowingSpeaker? = nil) -> ShadowingPracticeRequest? {
        let section = model.player?.spot?.section ?? model.section ?? 0
        let raw = (try? model.core.spokenSentences(bookId: model.bookID, section: section)) ?? []
        var items: [ShadowingPracticeItem] = []
        var mappedIndex = 0
        let targetRaw = model.player?.spot?.sentence ?? model.sentence
        for (idx, line) in raw.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { continue }
            if idx <= targetRaw { mappedIndex = items.count }
            items.append(ShadowingPracticeItem(id: "sec-\(section)-\(idx)", text: trimmed, translation: model.cachedSectionTranslations[section]?[trimmed]))
        }
        guard !items.isEmpty else { return nil }
        model.player?.pause()
        let lang = model.player?.language ?? model.detail?.summary.language ?? "auto"
        return makeBookRequest(
            model: model,
            mode: .stream,
            items: items,
            initialIndex: min(mappedIndex, items.count - 1),
            fullText: items[min(mappedIndex, items.count - 1)].text,
            contextSentence: nil,
            initialWordInfo: nil,
            language: lang,
            section: section,
            speaker: speaker ?? .shared
        )
    }

    @MainActor
    static func forBookSelection(
        model: ReaderModel,
        rawText: String,
        contextSentence: String? = nil,
        initialWordInfo: ShadowingWordInfo? = nil,
        forceWord: Bool = false,
        section: UInt32? = nil,
        speaker: ShadowingSpeaker? = nil,
        languageOverride: String? = nil
    ) -> ShadowingPracticeRequest? {
        let classified = ShadowingTextSplitter.classify(rawText, forceWord: forceWord)
        guard !classified.items.isEmpty else { return nil }
        model.player?.pause()
        let sec = section ?? model.player?.spot?.section ?? model.section ?? 0
        let trimmedOverride = languageOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let lang = (trimmedOverride?.isEmpty == false ? trimmedOverride : nil) ?? model.player?.language ?? model.detail?.summary.language ?? "auto"
        let trimmedCtx = contextSentence?.trimmingCharacters(in: .whitespacesAndNewlines)
        let usableCtx: String? = (trimmedCtx != nil && trimmedCtx != classified.fullText && !(trimmedCtx?.isEmpty ?? true)) ? trimmedCtx : nil
        return makeBookRequest(
            model: model,
            mode: classified.mode,
            items: classified.items,
            initialIndex: 0,
            fullText: classified.fullText,
            contextSentence: usableCtx,
            initialWordInfo: initialWordInfo,
            language: lang,
            section: sec,
            speaker: speaker ?? .shared
        )
    }

    @MainActor
    private static func makeBookRequest(
        model: ReaderModel,
        mode: ShadowingPracticeMode,
        items: [ShadowingPracticeItem],
        initialIndex: Int,
        fullText: String,
        contextSentence: String?,
        initialWordInfo: ShadowingWordInfo?,
        language: String,
        section: UInt32,
        speaker: ShadowingSpeaker
    ) -> ShadowingPracticeRequest {
        ShadowingPracticeRequest(
            mode: mode,
            items: items,
            initialIndex: initialIndex,
            fullText: fullText,
            contextSentence: contextSentence,
            initialWordInfo: initialWordInfo,
            language: language,
            dataDir: model.library?.dataDir ?? LiveVoiceModel.context?.dataDir,
            onPlayOriginal: { item, rate, _, progress, onFinish in
                model.player?.pause()
                let resolvedLang = ShadowingTextSplitter.effectiveLanguage(language: language, text: item.text)
                let voice = model.player?.currentVoice(for: resolvedLang)
                speaker.speak(text: item.text, language: resolvedLang, voice: voice, rate: rate, onProgress: progress, onFinish: onFinish)
            },
            onStopOriginal: {
                speaker.stopSpeech()
            },
            onLookupWord: { word in
                let clean = ShadowingTextSplitter.cleanLookupToken(word)
                guard !clean.isEmpty else { return nil }
                if let entry = (try? model.core.lookUp(word: clean)) ?? nil {
                    let sys = SystemDictionary.define(clean)
                    return ShadowingWordInfo(phonetic: sys?.phonetic, meaning: entry.summary)
                }
                if let sys = SystemDictionary.define(clean) {
                    let pos = sys.partOfSpeech.map { "\($0) " } ?? ""
                    return ShadowingWordInfo(phonetic: sys.phonetic, meaning: pos + sys.meaning)
                }
                return nil
            },
            isWordSaved: { word in
                let clean = ShadowingTextSplitter.cleanLookupToken(word).lowercased()
                guard !clean.isEmpty else { return false }
                let words = (try? model.core.words()) ?? []
                return words.contains { $0.word.lowercased() == clean }
            },
            onToggleVocab: { word, info, context, save in
                let clean = ShadowingTextSplitter.cleanLookupToken(word)
                guard !clean.isEmpty else { return false }
                do {
                    if save {
                        _ = try model.core.addWord(
                            word: clean,
                            phonetic: info?.phonetic,
                            meaning: info?.meaning,
                            book: model.bookID,
                            section: section,
                            sentence: UInt32(model.player?.spot?.sentence ?? 0),
                            context: context ?? ""
                        )
                    } else {
                        try model.core.deleteWord(word: clean)
                    }
                    NotificationCenter.default.post(name: .vocabChanged, object: nil)
                    return save
                } catch {
                    return !save
                }
            }
        )
    }
}

enum ShadowingTextSplitter {
    static func containsHan(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
                || (0x20000...0x2CEAF).contains(scalar.value)
        }
    }

    static func containsKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x3040...0x30FF).contains(scalar.value)
        }
    }

    static func containsHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0xAC00...0xD7AF).contains(scalar.value)
                || (0x1100...0x11FF).contains(scalar.value)
                || (0x3130...0x318F).contains(scalar.value)
        }
    }

    /// Unspaced CJK scripts (Chinese Hanzi & Japanese Kana). Korean Hangul is space-delimited and excluded.
    static func containsCJK(_ text: String) -> Bool {
        !containsHangul(text) && (containsHan(text) || containsKana(text))
    }

    static func isUnspacedLanguage(_ lang: String, text: String) -> Bool {
        let primary = lang.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        if primary == "zh" || primary == "ja" || primary == "yue" { return true }
        if primary == "ko" { return false }
        return (primary.isEmpty || primary == "auto") ? containsCJK(text) : false
    }

    static func effectiveLanguage(language: String, text: String) -> String {
        let norm = CohereListener.normalizeRequestLanguage(language)
        if norm != "auto" { return norm }
        if containsHangul(text) { return "ko" }
        if containsKana(text) { return "ja" }
        if containsHan(text) { return "zh" }
        return "en"
    }

    static func cleanLookupToken(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols))
    }

    static func isSingleWord(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let terminalSet = CharacterSet(charactersIn: "。！？.!?;；，,：:\n\r")
        if trimmed.unicodeScalars.dropLast().contains(where: { terminalSet.contains($0) }) {
            return false
        }
        let core = cleanLookupToken(trimmed)
        guard !core.isEmpty else { return false }
        if containsCJK(core) {
            return core.count <= 4 && !core.contains(where: { $0.isWhitespace })
        }
        let parts = core.split(whereSeparator: { $0.isWhitespace })
        return parts.count == 1 && core.count <= 32
    }

    static func splitSentences(_ raw: String) -> [String] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }
        let terminators: Set<Character> = ["。", "！", "？", "!", "?", ";", "；"]
        let closers: Set<Character> = ["”", "’", "\"", "'", "」", "』", ")", "）", "】", "]"]
        var results: [String] = []
        var buffer = ""
        let chars = Array(normalized)
        var i = 0
        func flush() {
            let clean = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { results.append(clean) }
            buffer = ""
        }
        while i < chars.count {
            let ch = chars[i]
            if ch == "\n" {
                flush()
                i += 1
                continue
            }
            buffer.append(ch)
            let isPeriodEnd = ch == "." && (i + 1 == chars.count || chars[i + 1].isWhitespace || closers.contains(chars[i + 1]))
            if terminators.contains(ch) || isPeriodEnd {
                while i + 1 < chars.count && closers.contains(chars[i + 1]) {
                    i += 1
                    buffer.append(chars[i])
                }
                flush()
            }
            i += 1
        }
        flush()
        return results
    }

    static func classify(_ raw: String, forceWord: Bool = false) -> (mode: ShadowingPracticeMode, items: [ShadowingPracticeItem], fullText: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (.phrase, [], "") }
        if forceWord || isSingleWord(trimmed) {
            let clean = forceWord ? (cleanLookupToken(trimmed).isEmpty ? trimmed : cleanLookupToken(trimmed)) : trimmed
            return (.word, [ShadowingPracticeItem(id: "word-0", text: clean)], clean)
        }
        let segments = splitSentences(trimmed)
        if segments.count >= 2 {
            let items = segments.enumerated().map { ShadowingPracticeItem(id: "seg-\($0.offset)", text: $0.element) }
            return (.para, items, trimmed)
        }
        let single = segments.first ?? trimmed
        return (.phrase, [ShadowingPracticeItem(id: "phrase-0", text: single)], single)
    }

    static func displayWords(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }
}

enum ShadowingPosition {
    case fraction(Double)
    case spoken(NSRange)
    case recording(seconds: Double, duration: Double)
}

typealias ShadowingProgress = @MainActor (ShadowingPosition) -> Void

/// Speech delegate offsets and NSString ranges both use UTF-16. For audio without
/// boundaries, reuse the caption engine's punctuation-aware timing estimates.
struct ShadowingTimeline {
    private let cues: [(range: NSRange, start: Double, end: Double)]

    private let recorded: [(range: NSRange, start: Double, end: Double)]

    init(_ text: String, recordingReport: ShadowingReport? = nil) {
        recorded = Self.aligned(text, recordingReport).compactMap { range, token in
            guard let start = token.t0, let end = token.t1, end > start else { return nil }
            return (range, start, end)
        }
        var offset = 0
        cues = captionTokenTimings(text: text).compactMap { span in
            let range = NSRange(location: offset, length: span.text.utf16.count)
            offset += range.length
            guard span.text.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
            return (range, span.startRatio, span.endRatio)
        }
    }

    func locate(_ position: ShadowingPosition) -> (Double, NSRange?) {
        switch position {
        case .fraction(let f):
            let fraction = min(1, max(0, f))
            let cue = cues.last { $0.start <= fraction } ?? cues.first
            return (fraction, cue?.range)
        case .recording(let seconds, let duration):
            let f = duration > 0 ? min(1, max(0, seconds / duration)) : 0
            guard !recorded.isEmpty else { return locate(.fraction(f)) }
            return (f, recorded.first { $0.start <= seconds && seconds < $0.end }?.range)
        case .spoken(let range):
            let end = cues.last { $0.range.location < NSMaxRange(range) }?.end ?? 0
            return (end == cues.last?.end ? 1 : end, range)
        }
    }

    static func mistakes(in text: String, report: ShadowingReport?) -> [NSRange] {
        aligned(text, report).compactMap { range, token in token.kind == .matched ? nil : range }
    }

    private static func aligned(_ text: String, _ report: ShadowingReport?) -> [(NSRange, ShadowToken)] {
        guard let report else { return [] }
        var start = text.startIndex
        return report.tokens.compactMap { token in
            guard !token.expected.isEmpty,
                  let found = text.range(of: token.expected, range: start..<text.endIndex) else { return nil }
            start = found.upperBound
            return (NSRange(found, in: text), token)
        }
    }
}

/// Self-contained pitch-preserving short-text speaker (rendered Voice or AVSpeechSynthesizer fallback)
/// and local WAV clip replayer used by `ShadowingPracticeSheet`.
@MainActor
final class ShadowingSpeaker: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    static let shared = ShadowingSpeaker()

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private var engineWired = false
    private let synthesizer = AVSpeechSynthesizer()
    private var renderTask: Task<Void, Never>?
    private var speechGen = 0
    private var speechProgress: ShadowingProgress?
    private var bufferClock: Task<Void, Never>?
    private var clipClock: Task<Void, Never>?
    private var speechFinish: (@MainActor (Bool) -> Void)?
    private var activeUtterance: (id: ObjectIdentifier, gen: Int)?

    private var clipPlayer: AVAudioPlayer?
    private var clipFinish: (@MainActor () -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(text: String, language: String, voice: (any Voice)?, rate: Float, onProgress: @escaping ShadowingProgress, onFinish: @escaping @MainActor (Bool) -> Void) {
        stopSpeech()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            onFinish(false)
            return
        }
        let clampedRate = max(0.5, min(1.5, rate))
        speechGen += 1
        let gen = speechGen
        speechFinish = onFinish
        speechProgress = onProgress
        Voices.stopPreview()
        Voices.claimPreviewAudio()

        if let sysVoice = voice as? SystemVoice {
            speakSystem(trimmed, language: language, preferredVoiceID: sysVoice.id, rate: clampedRate, gen: gen)
        } else if let voice {
            renderTask = Task {
                do {
                    guard let speech = try await voice.render(trimmed, language: language), !Task.isCancelled, self.speechGen == gen else {
                        if self.speechGen == gen { self.completeSpeech(gen: gen, succeeded: false) }
                        return
                    }
                    self.playBuffer(speech.buffer, rate: clampedRate, gen: gen)
                } catch {
                    guard !Task.isCancelled, self.speechGen == gen else { return }
                    self.speakSystem(trimmed, language: language, preferredVoiceID: nil, rate: clampedRate, gen: gen)
                }
            }
        } else {
            speakSystem(trimmed, language: language, preferredVoiceID: nil, rate: clampedRate, gen: gen)
        }
    }

    private func playBuffer(_ buffer: AVAudioPCMBuffer, rate: Float, gen: Int) {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, policy: .default, options: [.duckOthers])
        try? session.setActive(true)
        #endif
        if !engineWired {
            engine.attach(playerNode)
            engine.attach(timePitch)
            engine.connect(playerNode, to: timePitch, format: Speech.format)
            engine.connect(timePitch, to: engine.mainMixerNode, format: Speech.format)
            engineWired = true
        }
        playerNode.stop()
        timePitch.rate = rate
        timePitch.pitch = 0
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                completeSpeech(gen: gen, succeeded: false)
                return
            }
        }
        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.completeSpeech(gen: gen)
            }
        }
        playerNode.play()
        let frames = Double(buffer.frameLength)
        bufferClock = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, self.speechGen == gen, frames > 0 {
                if let time = self.playerNode.lastRenderTime,
                   let sample = self.playerNode.playerTime(forNodeTime: time) {
                    self.speechProgress?(.fraction(Double(sample.sampleTime) / frames))
                }
                try? await Task.sleep(for: .milliseconds(45))
            }
        }
    }

    private func speakSystem(_ text: String, language: String, preferredVoiceID: String?, rate: Float, gen: Int) {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, policy: .default, options: [.duckOthers])
        try? session.setActive(true)
        #endif
        let utterance = AVSpeechUtterance(string: text)
        let bcp47: String = switch language.lowercased() {
        case "zh": "zh-CN"
        case "yue": "zh-HK"
        case "en": "en-US"
        case "ja": "ja-JP"
        case "ko": "ko-KR"
        default: language
        }
        utterance.voice = preferredVoiceID.flatMap(AVSpeechSynthesisVoice.init(identifier:))
            ?? ForeignPrefs.voice(for: bcp47)
            ?? AVSpeechSynthesisVoice(language: bcp47)
        let target = AVSpeechUtteranceDefaultSpeechRate * rate
        utterance.rate = max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, target))
        activeUtterance = (ObjectIdentifier(utterance), gen)
        synthesizer.speak(utterance)
    }

    func stopSpeech() {
        speechGen += 1
        bufferClock?.cancel()
        speechProgress = nil
        renderTask?.cancel()
        renderTask = nil
        speechFinish = nil
        activeUtterance = nil
        if engineWired {
            playerNode.stop()
            if engine.isRunning { engine.stop() }
        }
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }

    func playClip(url: URL, onProgress: @escaping ShadowingProgress, onFinish: @escaping @MainActor () -> Void) -> Bool {
        stopClip()
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .default, options: [])
        try? session.setActive(true)
        #endif
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return false }
        clipPlayer = player
        clipFinish = onFinish
        player.delegate = self
        player.prepareToPlay()
        if !player.play() {
            clipPlayer = nil
            clipFinish = nil
            return false
        }
        clipClock = Task { @MainActor [weak self, weak player] in
            while !Task.isCancelled, let player, self?.clipPlayer === player, player.duration > 0 {
                onProgress(.recording(seconds: player.currentTime, duration: player.duration))
                try? await Task.sleep(for: .milliseconds(45))
            }
        }
        return true
    }

    func stopClip() {
        clipClock?.cancel()
        clipFinish = nil
        clipPlayer?.stop()
        clipPlayer?.delegate = nil
        clipPlayer = nil
    }

    private func completeSpeech(gen: Int, succeeded: Bool = true) {
        guard speechGen == gen else { return }
        if engineWired && engine.isRunning && !playerNode.isPlaying {
            engine.stop()
        }
        bufferClock?.cancel()
        speechProgress = nil
        let cb = speechFinish
        speechFinish = nil
        cb?(succeeded)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        let uid = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.activeUtterance?.id == uid else { return }
            self.speechProgress?(.spoken(range))
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let uid = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let active = self.activeUtterance, active.id == uid else { return }
            self.activeUtterance = nil
            self.completeSpeech(gen: active.gen)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let uid = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let active = self.activeUtterance, active.id == uid else { return }
            self.activeUtterance = nil
            self.completeSpeech(gen: active.gen, succeeded: false)
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.clipPlayer === player else { return }
            let cb = self.clipFinish
            self.clipPlayer = nil
            self.clipFinish = nil
            cb?()
        }
    }
}

private struct ShadowingPalette {
    let dark: Bool
    var surface: Color { dark ? Color(yy: YYRGBA(42, 46, 46)) : Color(yy: YYRGBA(255, 255, 255)) }
    var inset: Color { dark ? Color(yy: YYRGBA(38, 40, 47)) : Color(yy: YYRGBA(240, 244, 242)) }
    var chipBg: Color { dark ? Color(yy: YYRGBA(35, 37, 43)) : Color(yy: YYRGBA(244, 246, 245)) }
    var hairline: Color { dark ? Color(yy: YYRGBA(255, 255, 255, 0.10)) : Color(yy: YYRGBA(18, 20, 24, 0.085)) }
    var ink: Color { dark ? Color(yy: YYRGBA(242, 243, 245)) : Color(yy: YYRGBA(72, 80, 77)) }
    var secondary: Color { dark ? Color(yy: YYRGBA(169, 172, 184)) : Color(yy: YYRGBA(100, 110, 106)) }
    var muted: Color { dark ? Color(yy: YYRGBA(120, 123, 135)) : Color(yy: YYRGBA(122, 132, 128)) }
    var ok: Color { dark ? Color(yy: YYRGBA(175, 203, 192)) : Color(yy: YYRGBA(76, 105, 95)) }
    var okSoft: Color { dark ? Color(yy: YYRGBA(175, 203, 192, 0.14)) : Color(yy: YYRGBA(76, 105, 95, 0.09)) }
    var warn: Color { dark ? Color(yy: YYRGBA(223, 173, 91)) : Color(yy: YYRGBA(158, 107, 30)) }
    var coral: Color { dark ? Color(yy: YYRGBA(239, 123, 112)) : Color(yy: YYRGBA(194, 65, 54)) }
    var coralSoft: Color { dark ? Color(yy: YYRGBA(239, 123, 112, 0.12)) : Color(yy: YYRGBA(194, 65, 54, 0.065)) }
    var coralEdge: Color { dark ? Color(yy: YYRGBA(239, 123, 112, 0.26)) : Color(yy: YYRGBA(194, 65, 54, 0.18)) }
    var orbRec: Color { dark ? Color(yy: YYRGBA(214, 90, 77)) : Color(yy: YYRGBA(201, 75, 62)) }
    var scrim: Color { dark ? Color(yy: YYRGBA(0, 0, 0, 0.52)) : Color(yy: YYRGBA(43, 52, 49, 0.13)) }
}

private struct ShadowingErrorChipData: Identifiable {
    let id: String
    let expected: String
    let heard: String?
    let missed: Bool
}

private struct ShadowingFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6
    var centered: Bool = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var rows: [[(LayoutSubview, CGSize)]] = []
        var current: [(LayoutSubview, CGSize)] = []
        var rowWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            let added = current.isEmpty ? size.width : horizontalSpacing + size.width
            if !current.isEmpty && rowWidth + added > bounds.width + 0.5 {
                rows.append(current)
                current = [(subview, size)]
                rowWidth = size.width
            } else {
                current.append((subview, size))
                rowWidth += added
            }
        }
        if !current.isEmpty { rows.append(current) }

        var y = bounds.minY
        for row in rows {
            let totalW = row.reduce(CGFloat(0)) { $0 + $1.1.width } + horizontalSpacing * CGFloat(max(0, row.count - 1))
            let rowH = row.map(\.1.height).max() ?? 0
            var x = centered ? bounds.minX + max(0, (bounds.width - totalW) / 2) : bounds.minX
            for (subview, size) in row {
                subview.place(at: CGPoint(x: x, y: y + (rowH - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + horizontalSpacing
            }
            y += rowH + verticalSpacing
        }
    }
}

private struct ShadowingDrillState {
    let word: String
    let info: ShadowingWordInfo?
    let saved: Bool
}

/// 阅读器与播客共用。练习句游标和本轮待练标记只属于此面板。
struct ShadowingPracticeSheet: View {
    let request: ShadowingPracticeRequest
    let onClose: () -> Void
    var onHeightChanged: ((CGFloat) -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @State private var baseMode: ShadowingPracticeMode
    @State private var items: [ShadowingPracticeItem]
    @State private var fullText: String
    @State private var currentIndex: Int
    @State private var paraWhole = false
    @State private var drill: ShadowingDrillState?
    @State private var wordInfo: ShadowingWordInfo?
    @State private var wordSaved = false

    @State private var speed: Float = 1.0
    @State private var blindListen = false
    @State private var peekRevealed = false

    @State private var recorder = SampleRecorder()
    @State private var analyzing = false
    @State private var playingOriginal = false
    @State private var sounding: NSRange?
    @State private var progress = 0.0
    @State private var playingMine = false
    @State private var reports: [String: ShadowingReport] = [:]
    @State private var drillReport: ShadowingReport?
    @State private var lastRecordingURL: URL?
    @State private var drillRecordingURL: URL?
    @State private var errorHint: String?
    private enum FollowUp { case none, record, compare }
    @State private var followUp = FollowUp.none
    @State private var listenFirst = true
    @State private var playOnStep = false
    @State private var manualStop = false
    @State private var showTranslation = true
    @State private var requestingMic = false
    @State private var picking = false
    @State private var pinned: Set<String> = []
    @State private var playbackToken = UUID()
    @Environment(\.scenePhase) private var scenePhase
    @State private var hoveredWordKey: String?
    @State private var attemptToken = UUID()

    init(request: ShadowingPracticeRequest, onClose: @escaping () -> Void, onHeightChanged: ((CGFloat) -> Void)? = nil) {
        self.request = request
        self.onClose = onClose
        self.onHeightChanged = onHeightChanged
        _baseMode = State(initialValue: request.mode)
        _items = State(initialValue: request.items)
        _fullText = State(initialValue: request.fullText)
        _currentIndex = State(initialValue: max(0, min(request.initialIndex, max(0, request.items.count - 1))))
        _wordInfo = State(initialValue: request.initialWordInfo)
    }

    private var pal: ShadowingPalette { ShadowingPalette(dark: scheme == .dark) }
    private var isWordView: Bool { drill != nil || baseMode == .word }
    private var canStep: Bool {
        guard drill == nil else { return false }
        switch baseMode {
        case .stream: return items.count > 1
        case .para: return !paraWhole && items.count > 1
        case .word, .phrase: return false
        }
    }

    private var activeItem: ShadowingPracticeItem {
        if let drill {
            return ShadowingPracticeItem(id: "drill-\(drill.word)", text: drill.word)
        }
        if baseMode == .para && paraWhole {
            return ShadowingPracticeItem(id: "para-whole", text: fullText)
        }
        let safe = max(0, min(currentIndex, max(0, items.count - 1)))
        return items.isEmpty ? ShadowingPracticeItem(id: "empty", text: fullText) : items[safe]
    }

    private var activeReport: ShadowingReport? {
        drill != nil ? drillReport : reports[activeItem.id]
    }

    private var activeRecordingURL: URL? {
        drill != nil ? drillRecordingURL : lastRecordingURL
    }

    private var effectiveLanguage: String {
        ShadowingTextSplitter.effectiveLanguage(language: request.language, text: activeItem.text)
    }

    private var activeWordInfo: ShadowingWordInfo? {
        drill?.info ?? wordInfo
    }

    private var activeWordSaved: Bool {
        drill?.saved ?? wordSaved
    }

    private var panelHeight: CGFloat {
        if picking { return 404 }
        if isWordView { return activeRecordingURL == nil ? 350 : 408 }
        let long = activeItem.text.count > 105 || paraWhole
        return (long ? 375 : 292) + (activeReport == nil ? 0 : 62) + (errorHint == nil ? 0 : 30)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            if picking {
                sentencePicker
            } else {
                ScrollView {
                    VStack(alignment: isWordView ? .center : .leading, spacing: 9) {
                        if isWordView { wordBody } else { passageBody }
                    }
                    .frame(maxWidth: .infinity, alignment: isWordView ? .center : .leading)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 7)
                }
                .id(activeItem.id)
                .disabled(busy)
                if busy || errorHint != nil {
                    statusStrip
                } else {
                    playbackBar
                }
                Rectangle().fill(pal.hairline).frame(height: 0.5).padding(.horizontal, 20)
                bottomThumbBar
            }
        }
        .background(pal.surface)
        .tint(pal.secondary)
        .onAppear {
            onHeightChanged?(panelHeight)
            if baseMode == .word {
                let text = activeItem.text
                if wordInfo == nil { wordInfo = request.onLookupWord?(text) }
                wordSaved = request.isWordSaved?(text) ?? false
            }
        }
        .onChange(of: blindListen) { _, _ in peekRevealed = false }
        .onChange(of: panelHeight) { _, height in onHeightChanged?(height) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { stopPlaybackAndDiscardRecording() }
        }
        .onDisappear { cleanupAllMedia() }
    }

    private var busy: Bool { requestingMic || recorder.starting || recorder.recording || analyzing }

    private var headerBar: some View {
        HStack(spacing: 4) {
            if drill != nil {
                Button { exitDrill() } label: {
                    Label(String(localized: "返回句中"), systemImage: "chevron.left")
                }
            } else {
                Image(systemName: "waveform")
                Text(isWordView ? String(localized: "单词跟读") : String(localized: "跟读"))
                    .fontWeight(.semibold)
                if canStep {
                    Button {
                        stopOriginal()
                        stopMine()
                        picking.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Text("\(currentIndex + 1) / \(items.count)").monospacedDigit()
                            Image(systemName: picking ? "chevron.up" : "chevron.down").font(.caption2)
                        }.frame(height: 36)
                    }.disabled(busy)
                }
            }
            Spacer(minLength: 0)
            if let subtitle = activeItem.subtitle, !picking {
                Text(subtitle).font(.yy(size: 11)).foregroundStyle(pal.muted).lineLimit(1)
            }
            if canStep && !picking {
                Button {
                    if !pinned.insert(activeItem.id).inserted { pinned.remove(activeItem.id) }
                } label: {
                    Image(systemName: pinned.contains(activeItem.id) ? "bookmark.fill" : "bookmark")
                        .frame(width: 34, height: 38).contentShape(Rectangle())
                }.accessibilityLabel(String(localized: "本轮待练"))
            }
            if !picking {
                Menu {
                    Toggle(String(localized: "听后跟读"), isOn: $listenFirst)
                    Toggle(String(localized: "手动结束录音"), isOn: $manualStop)
                    if canStep { Toggle(String(localized: "切句时播放原声"), isOn: $playOnStep) }
                    if !isWordView {
                        Toggle(String(localized: "盲听"), isOn: $blindListen)
                        if activeItem.translation?.isEmpty == false {
                            Toggle(String(localized: "显示译文"), isOn: $showTranslation)
                        }
                        if baseMode == .para {
                            Button(paraWhole ? String(localized: "逐句练") : String(localized: "整段连读")) {
                                jumpToIndex(currentIndex)
                                paraWhole.toggle()
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 32, height: 38).contentShape(Rectangle())
                }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                #endif
                .fixedSize()
                .disabled(busy || playingOriginal)
                .accessibilityLabel(String(localized: "跟读设置"))
            }
            Button { cleanupAllMedia(); onClose() } label: {
                Image(systemName: "xmark").frame(width: 34, height: 38).contentShape(Rectangle())
            }.accessibilityLabel(String(localized: "关闭"))
        }
        .font(.yy(size: 13))
        .foregroundStyle(pal.secondary)
        .buttonStyle(.plain)
        .padding(.leading, 21).padding(.trailing, 11).padding(.top, 11).padding(.bottom, 5)
    }

    private var sentencePicker: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(items.indices.filter { pinned.contains(items[$0].id) }, id: \.self) { idx in
                        sentenceRow(idx, saved: true)
                    }
                    ForEach(items.indices, id: \.self) { idx in
                        sentenceRow(idx, saved: false).id(idx)
                    }
                }
            }
            .onAppear {
                if pinned.isEmpty { proxy.scrollTo(currentIndex, anchor: .center) }
            }
        }.padding(.horizontal, 16).padding(.bottom, 14)
    }

    private func sentenceRow(_ index: Int, saved: Bool) -> some View {
        Button {
            if index != currentIndex { jumpToIndex(index) }
            picking = false
        } label: {
            HStack {
                if saved { Image(systemName: "bookmark.fill") }
                Text("\(index + 1)").monospacedDigit().foregroundStyle(pal.muted)
                if !blindListen {
                    Text(items[index].text).lineLimit(2).multilineTextAlignment(.leading)
                }
                if let report = reports[items[index].id] { Text("\(Int(report.accuracyPct))%") }
                Spacer()
            }
            .font(.yy(size: 14)).foregroundStyle(pal.ink).padding(10)
            .background(currentIndex == index ? pal.inset : Color.clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var wordBody: some View {
        let word = activeItem.text
        let isCjk = ShadowingTextSplitter.containsCJK(word)
        let font: SwiftUI.Font = isCjk
            ? PodcastStyle.songti(32)
            : .custom("Georgia", size: word.count > 16 ? 25 : 32)

        return VStack(spacing: 7) {
            Button {
                playOriginal(at: speed)
            } label: {
                Text(word)
                    .font(font)
                    .foregroundStyle(sounding == nil ? wordHeadlineColor : pal.ok)
                    .underline(sounding != nil || activeReport?.tokens.contains { $0.kind != .matched } == true,
                               pattern: sounding != nil ? .solid : .dot, color: sounding != nil ? pal.ok : pal.warn)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(recorder.recording || recorder.starting)

            if let phonetic = activeWordInfo?.phonetic, !phonetic.isEmpty {
                Text(phonetic)
                    .font(.system(size: 13.5, design: .monospaced))
                    .foregroundStyle(pal.muted)
            }

            if let meaning = activeWordInfo?.meaning, !meaning.isEmpty {
                Text(meaning)
                    .font(.yy(size: 13))
                    .foregroundStyle(pal.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 320)
            }

            if let report = activeReport {
                wordVerdictPill(report)
                    .padding(.top, 4)
            }

            wordActionChips
                .padding(.top, 2)
        }
    }

    private var wordHeadlineColor: Color {
        guard let report = activeReport else { return pal.ink }
        let matched = report.accuracyPct >= 95 || (report.tokens.count == 1 && report.tokens[0].kind == .matched)
        return matched ? pal.ok : pal.ink
    }

    @ViewBuilder
    private func wordVerdictPill(_ report: ShadowingReport) -> some View {
        let matched = report.accuracyPct >= 95 || (report.tokens.count == 1 && report.tokens[0].kind == .matched)
        let heardText = report.tokens.compactMap { $0.heard?.trimmingCharacters(in: .whitespacesAndNewlines) }.first(where: { !$0.isEmpty })
        HStack(spacing: 6) {
            Circle()
                .fill(matched ? pal.ok : pal.coral)
                .frame(width: 6, height: 6)
            if matched {
                Text(String(localized: "读准了"))
                    .font(.yy(size: 12.5, weight: .semibold))
                    .foregroundStyle(pal.ok)
            } else if let heardText {
                Text(String(localized: "听起来像「\(heardText)」，再试一次"))
                    .font(.yy(size: 12.5, weight: .medium))
                    .foregroundStyle(pal.coral)
            } else {
                Text(String(localized: "未识别到清晰发音，再试一次"))
                    .font(.yy(size: 12.5, weight: .medium))
                    .foregroundStyle(pal.coral)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(matched ? pal.okSoft : pal.coralSoft, in: Capsule())
        .overlay(Capsule().strokeBorder(matched ? pal.ok.opacity(0.22) : pal.coralEdge, lineWidth: 0.5))
    }

    private var wordActionChips: some View {
        let report = activeReport
        let missed = report.map { !($0.accuracyPct >= 95 || ($0.tokens.count == 1 && $0.tokens[0].kind == .matched)) } ?? false
        let showContext = drill == nil && request.contextSentence != nil
        let showVocab = request.onToggleVocab != nil && !ShadowingTextSplitter.cleanLookupToken(activeItem.text).isEmpty
        return ShadowingFlowLayout(horizontalSpacing: 8, verticalSpacing: 8, centered: true) {
            if missed {
                neutralChip(symbol: "tortoise", title: String(localized: "0.75× 慢读")) {
                    speed = 0.75
                    playOriginal(at: 0.75)
                }
            }
            if showVocab {
                neutralChip(
                    symbol: activeWordSaved ? "checkmark" : "plus",
                    title: activeWordSaved ? String(localized: "已收生词本") : String(localized: "生词本"),
                    highlighted: activeWordSaved
                ) {
                    toggleSaveCurrentWord()
                }
            }
            if showContext, let ctx = request.contextSentence {
                neutralChip(symbol: "text.quote", title: String(localized: "在原句中练"), trailingChevron: true) {
                    stopPlaybackAndDiscardRecording()
                    withAnimation(YYMotion.quick) {
                        baseMode = .phrase
                        items = [ShadowingPracticeItem(id: "ctx-0", text: ctx)]
                        fullText = ctx
                        currentIndex = 0
                        clearRecording(&lastRecordingURL)
                        errorHint = nil
                    }
                }
            }
        }
    }

    // MARK: - Passage Body (`phrase` / `para` / `stream`)

    @ViewBuilder
    private var passageBody: some View {
        let report = activeReport
        let text = activeItem.text
        let dense = (baseMode == .para && paraWhole) || text.count > 140
        let isUnspaced = ShadowingTextSplitter.isUnspacedLanguage(effectiveLanguage, text: text)

        if blindListen && !peekRevealed && report == nil {
            VStack(spacing: 12) {
                Image(systemName: "ear")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(pal.muted)
                Text(String(localized: "盲听中 · 先听原句再开口跟读"))
                    .font(.yy(size: 13))
                    .foregroundStyle(pal.secondary)
                neutralChip(symbol: "eye", title: String(localized: "查看原文")) {
                    withAnimation(YYMotion.quick) { peekRevealed = true }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 65)
            .padding(6)
            .background(pal.chipBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(pal.hairline, lineWidth: 0.5))
        } else {
            let issues = ShadowingTimeline.mistakes(in: text, report: report)
            if isUnspaced {
                Text(styledPassage(text, issues: issues))
                    .font(PodcastStyle.songti(dense ? 17.5 : 21))
                    .lineSpacing(dense ? 8 : 10)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                interactiveWords(text: text, issues: issues, fontSize: dense ? 17.5 : 21.5)
            }
            translationLine
            if let report { scoredFeedbackSection(report) }
        }
    }

    private func styledPassage(_ text: String, issues: [NSRange]) -> AttributedString {
        var out = AttributedString(text)
        out.foregroundColor = pal.ink
        func mark(_ range: NSRange, active: Bool) {
            guard let original = Range(range, in: text),
                  let start = AttributedString.Index(original.lowerBound, within: out),
                  let end = AttributedString.Index(original.upperBound, within: out) else { return }
            out[start..<end].foregroundColor = active ? pal.ok : pal.warn
            if active { out[start..<end].backgroundColor = pal.okSoft }
            out[start..<end].underlineStyle = Text.LineStyle(pattern: active ? .solid : .dot, color: active ? pal.ok : pal.warn)
        }
        for issue in issues { mark(issue, active: false) }
        if let sounding { mark(sounding, active: true) }
        return out
    }

    private func interactiveWords(text: String, issues: [NSRange], fontSize: CGFloat) -> some View {
        let words = text.split(whereSeparator: { $0.isWhitespace })
        return ShadowingFlowLayout(horizontalSpacing: 4, verticalSpacing: 4) {
            ForEach(Array(words.enumerated()), id: \.offset) { idx, part in
                let key = "plain-\(idx)"
                let hovered = hoveredWordKey == key
                let word = String(part)
                let range = NSRange(part.startIndex..<part.endIndex, in: text)
                let active = sounding.map { NSIntersectionRange(range, $0).length > 0 } ?? false
                let missed = issues.contains { NSIntersectionRange(range, $0).length > 0 }
                let clean = ShadowingTextSplitter.cleanLookupToken(word)
                Button {
                    if !clean.isEmpty { enterDrill(word: clean) }
                } label: {
                    Text(word)
                        .font(.custom("Georgia", size: fontSize))
                        .foregroundStyle(active ? pal.ok : missed ? pal.warn : pal.ink)
                        .underline(active || missed, pattern: active ? .solid : .dot, color: active ? pal.ok : pal.warn)
                        .padding(.vertical, 1)
                        .background(active ? pal.okSoft : hovered ? pal.inset : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .onHover { over in hoveredWordKey = over ? key : (hoveredWordKey == key ? nil : hoveredWordKey) }
                #endif
            }
        }
    }

    @ViewBuilder private var translationLine: some View {
        if showTranslation, let translation = activeItem.translation, !translation.isEmpty {
            Text(translation).font(.yy(size: 14)).foregroundStyle(pal.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func scoredFeedbackSection(_ report: ShadowingReport) -> some View {
        let issues = errorChips(for: report)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(Int(report.accuracyPct))%")
                if let pace = report.paceRatio { Text(String(format: "%.2f×", pace)) }
                if report.hesitationCount > 0 { Text(String(localized: "· 卡顿 \(report.hesitationCount)")) }
                if issues.isEmpty { Text(String(localized: "· 全句准确")) }
            }.font(.yy(size: 12).monospacedDigit()).foregroundStyle(pal.secondary)
            ForEach(issues) { issue in
                Button { enterDrill(word: issue.expected) } label: {
                    HStack {
                        Text(issue.missed ? String(localized: "未听到") + " " + issue.expected
                             : issue.expected + " → " + (issue.heard ?? ""))
                            .foregroundStyle(pal.warn)
                        Spacer()
                        Text(String(localized: "单练")).foregroundStyle(pal.secondary)
                        Image(systemName: "chevron.right").font(.caption2)
                    }.frame(minHeight: 30).contentShape(Rectangle())
                }.buttonStyle(.plain).font(.yy(size: 13))
            }
        }
    }

    private func errorChips(for report: ShadowingReport) -> [ShadowingErrorChipData] {
        var seen = Set<String>()
        var out: [ShadowingErrorChipData] = []
        for tok in report.tokens where tok.kind != .matched {
            let clean = ShadowingTextSplitter.cleanLookupToken(tok.expected)
            let label = clean.isEmpty ? tok.expected : clean
            let key = "\(label.lowercased())|\(tok.kind == .missed ? "m" : (tok.heard ?? ""))"
            guard seen.insert(key).inserted else { continue }
            out.append(ShadowingErrorChipData(
                id: key,
                expected: label,
                heard: tok.heard?.trimmingCharacters(in: .whitespacesAndNewlines),
                missed: tok.kind == .missed || (tok.heard?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            ))
        }
        return out
    }

    // MARK: - Status Strip & Bottom Thumb Bar

    @ViewBuilder
    private var statusStrip: some View {
        HStack(spacing: 7) {
            if requestingMic || recorder.starting {
                ProgressView().controlSize(.mini)
                Text(String(localized: "正在准备麦克风…"))
                    .font(.yy(size: 11.5))
                    .foregroundStyle(pal.muted)
            } else if analyzing {
                ProgressView().controlSize(.mini)
                Text(String(localized: "正在比对逐词发音与语速…"))
                    .font(.yy(size: 11.5))
                    .foregroundStyle(pal.muted)
            } else if recorder.recording {
                ShadowingLevelBars(level: CGFloat(recorder.levels.last ?? 0.16), tint: pal.orbRec)
                Text(String(localized: "正在收音 · \(PodcastFormat.clock(recorder.seconds))"))
                    .font(.yy(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(pal.secondary)
            } else if let errorHint {
                Circle().fill(pal.coral).frame(width: 5.5, height: 5.5)
                Text(errorHint)
                    .font(.yy(size: 11.5))
                    .foregroundStyle(pal.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 40)
        .padding(.horizontal, 18)
        .padding(.bottom, 6)
        if errorHint != nil && !busy { playbackBar }
    }

    private var progressWave: some View {
        Canvas { context, size in
            let count = max(1, Int(size.width / 5))
            for index in 0..<count {
                let t = Double(index)
                let distance = abs(t - progress * Double(count))
                let lift = progress > 0 ? max(0, 1 - distance / 3) * 6 : 0
                let height = 4 + lift + abs(sin(t * 0.41) * 13 + sin(t * 1.17) * 7)
                let rect = CGRect(x: t * 5, y: (size.height - height) / 2, width: 2.6, height: height)
                let played = t / Double(count) < progress
                context.fill(Path(roundedRect: rect, cornerRadius: 1.3), with: .color(played ? pal.ok : pal.secondary.opacity(0.34)))
            }
        }.frame(height: 34).contentShape(Rectangle())
    }

    private var playbackBar: some View {
        HStack(spacing: 8) {
            Button {
                if playingOriginal { stopOriginal() } else { playOriginal(at: speed) }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: playingOriginal ? "stop.fill" : "play.fill")
                        .frame(width: 33, height: 33).background(pal.chipBg, in: Circle())
                    if activeRecordingURL != nil { Text(String(localized: "原声")) }
                }
            }.accessibilityLabel(playingOriginal ? String(localized: "停止播放") : String(localized: "原声"))
            if activeRecordingURL != nil {
                Button { togglePlayMine() } label: {
                    Label(String(localized: "我的录音"), systemImage: playingMine ? "stop.fill" : "play.fill")
                }
                if playingMine || playingOriginal { progressWave } else { Spacer(minLength: 1) }
                Button { playOriginal(at: speed, then: .compare) } label: {
                    Label(String(localized: "对比回听"), systemImage: "repeat")
                }
            } else {
                Button {
                    if playingOriginal { stopOriginal() } else { playOriginal(at: speed) }
                } label: {
                    progressWave
                }.accessibilityLabel(String(localized: "原声"))
                if let duration = activeItem.durationSec {
                    Text(PodcastFormat.clock(duration)).monospacedDigit()
                }
            }
            YYSpeedMenu(rate: Double(speed), presets: YYPlaybackRate.practice, choose: { speed = Float($0) }) {
                HStack(spacing: 4) {
                    Text(YYPlaybackRate.label(Double(speed))).monospacedDigit()
                    Image(systemName: "chevron.down").font(.caption2)
                }
            }
            .disabled(playingOriginal)
        }
        .buttonStyle(.plain).font(.yy(size: 12)).foregroundStyle(pal.secondary)
        .lineLimit(1).minimumScaleFactor(0.8)
        .frame(minHeight: 45).padding(.horizontal, 20).padding(.bottom, 8)
    }

    private var bottomThumbBar: some View {
        HStack(spacing: 4) {
            if canStep { stepButton(previous: true) }
            Spacer(minLength: 0)
            Button {
                if recorder.recording { finishRecord() }
                else if followUp == .record { stopOriginal() }
                else if listenFirst { playOriginal(at: speed, then: .record) }
                else { startRecord() }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: recorder.recording || followUp == .record ? "stop.fill" : "mic")
                    Text(recorder.recording ? String(localized: "停止跟读") :
                         followUp == .record ? String(localized: "取消跟读") :
                         listenFirst ? String(localized: "听后跟读") : String(localized: "直接跟读"))
                }
                .font(.yy(size: 14, weight: .semibold))
                .foregroundStyle(recorder.recording ? pal.coral : pal.ok)
                .padding(.horizontal, 22).frame(minWidth: 132, minHeight: 42)
                .background(recorder.recording ? pal.coralSoft : pal.okSoft, in: Capsule())
            }.disabled(analyzing || requestingMic || recorder.starting)
            Spacer(minLength: 0)
            if canStep { stepButton(previous: false) }
        }
        .buttonStyle(.plain).lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal, 20).padding(.vertical, 13)
    }

    private func stepButton(previous: Bool) -> some View {
        let target = currentIndex + (previous ? -1 : 1)
        let label = previous ? String(localized: "上一句") : String(localized: "下一句")
        let arrow = Image(systemName: previous ? "chevron.left" : "chevron.right")
        return Button { jumpToIndex(target) } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    if previous { arrow.font(.caption2) }
                    Text(label)
                    if !previous { arrow.font(.caption2) }
                }.fixedSize()
                arrow.frame(width: 38)
            }
            .font(.yy(size: 13)).foregroundStyle(pal.secondary)
            .frame(maxWidth: 76, minHeight: 42).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .disabled(!items.indices.contains(target))
    }

    private func neutralChip(
        symbol: String,
        title: String,
        highlighted: Bool = false,
        compact: Bool = false,
        trailingChevron: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                Image(systemName: symbol)
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                Text(title)
                    .font(.yy(size: compact ? 11 : 12, weight: .medium))
                if trailingChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                }
            }
            .foregroundStyle(highlighted ? pal.ok : pal.ink)
            .padding(.horizontal, compact ? 9 : 11)
            .frame(height: compact ? 25 : 30)
            .background(highlighted ? pal.okSoft : pal.chipBg, in: Capsule())
            .overlay(Capsule().strokeBorder(highlighted ? pal.ok.opacity(0.24) : pal.hairline, lineWidth: 0.65))
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
    }

    // MARK: - Navigation & Drill Actions

    private func jumpToIndex(_ idx: Int) {
        let clamped = max(0, min(idx, max(0, items.count - 1)))
        stopPlaybackAndDiscardRecording()
        clearRecording(&lastRecordingURL)
        errorHint = nil
        peekRevealed = false
        let changed = currentIndex != clamped
        currentIndex = clamped
        if changed && playOnStep { playOriginal(at: speed) }
    }

    private func enterDrill(word: String) {
        let clean = ShadowingTextSplitter.cleanLookupToken(word)
        guard !clean.isEmpty else { return }
        stopPlaybackAndDiscardRecording()
        clearRecording(&drillRecordingURL)
        drillReport = nil
        errorHint = nil
        let info = request.onLookupWord?(clean)
        let saved = request.isWordSaved?(clean) ?? false
        withAnimation(YYMotion.quick) {
            drill = ShadowingDrillState(word: clean, info: info, saved: saved)
        }
        playOriginal(at: min(speed, 0.75))
    }

    private func exitDrill() {
        stopPlaybackAndDiscardRecording()
        clearRecording(&drillRecordingURL)
        drillReport = nil
        errorHint = nil
        withAnimation(YYMotion.quick) {
            drill = nil
        }
    }

    private func toggleSaveCurrentWord() {
        guard let toggle = request.onToggleVocab else { return }
        let word = activeItem.text
        let info = activeWordInfo
        let ctx: String? = drill != nil
            ? (baseMode == .para && paraWhole ? fullText : items[safe: currentIndex]?.text)
            : request.contextSentence
        let next = toggle(word, info, ctx, !activeWordSaved)
        if let current = drill {
            drill = ShadowingDrillState(word: current.word, info: current.info, saved: next)
        } else {
            wordSaved = next
        }
    }

    // MARK: - Playback & Recording Lifecycle

    private func updateProgress(_ position: ShadowingPosition, timeline: ShadowingTimeline) {
        let (fraction, range) = timeline.locate(position)
        progress = fraction
        sounding = range
    }

    private func resetProgress() {
        progress = 0
        sounding = nil
    }

    private func playOriginal(at rate: Float, then next: FollowUp = .none) {
        guard !busy else { return }
        stopMine()
        stopOriginal()
        errorHint = nil
        let token = playbackToken
        followUp = next
        playingOriginal = true
        let timeline = ShadowingTimeline(activeItem.text)
        request.onPlayOriginal(activeItem, rate, drill != nil, { position in
            guard playbackToken == token, playingOriginal else { return }
            updateProgress(position, timeline: timeline)
        }) { succeeded in
            guard playbackToken == token else { return }
            guard succeeded else {
                stopOriginal()
                errorHint = String(localized: "原声播放失败")
                return
            }
            Task { @MainActor in
                if next != .none { try? await Task.sleep(for: .milliseconds(250)) }
                guard playbackToken == token else { return }
                playingOriginal = false
                resetProgress()
                followUp = .none
                switch next {
                case .record: startRecord()
                case .compare: togglePlayMine()
                case .none: break
                }
            }
        }
    }

    private func stopOriginal() {
        playbackToken = UUID()
        followUp = .none
        playingOriginal = false
        resetProgress()
        request.onStopOriginal()
    }

    private func togglePlayMine() {
        if playingMine {
            stopMine()
            return
        }
        guard let url = activeRecordingURL, !recorder.recording, !recorder.starting else { return }
        stopOriginal()
        let timeline = ShadowingTimeline(activeItem.text, recordingReport: activeReport)
        playingMine = ShadowingSpeaker.shared.playClip(url: url, onProgress: { position in
            updateProgress(position, timeline: timeline)
        }) {
            resetProgress()
            playingMine = false
        }
    }

    private func stopMine() {
        playingMine = false
        resetProgress()
        ShadowingSpeaker.shared.stopClip()
    }

    private func startRecord() {
        guard !busy else { return }
        stopOriginal()
        stopMine()
        errorHint = nil
        let token = UUID()
        attemptToken = token
        requestingMic = true
        Task {
            let allowed = await SampleRecorder.allowed()
            guard attemptToken == token else { return }
            requestingMic = false
            guard allowed else {
                #if os(macOS)
                errorHint = String(localized: "请在「系统设置」中允许语阅使用麦克风")
                #else
                errorHint = String(localized: "请在「设置」中允许语阅使用麦克风")
                #endif
                return
            }
            recorder.silenceTimeout = manualStop ? 0 : 1.2
            recorder.onSilenceStop = { if attemptToken == token { finishRecord() } }
            if !(await recorder.startAsync()), attemptToken == token {
                recorder.onSilenceStop = nil
                errorHint = String(localized: "麦克风启动失败")
            }
        }
    }

    private func finishRecord() {
        guard recorder.recording, !analyzing else { return }
        recorder.onSilenceStop = nil
        let recordedSeconds = recorder.seconds
        analyzing = true
        let token = attemptToken
        let item = activeItem
        let inDrill = drill != nil
        let lang = effectiveLanguage
        let dir = request.dataDir ?? LiveVoiceModel.context?.dataDir
        let isWord = isWordView
        Task {
            guard let wav = await recorder.stopAsync() else {
                if attemptToken == token { analyzing = false }
                return
            }
            guard attemptToken == token else {
                try? FileManager.default.removeItem(at: wav)
                return
            }
            defer {
                if attemptToken == token { analyzing = false }
            }
            let minSec = isWord ? 0.18 : 0.25
            guard recordedSeconds >= minSec else {
                try? FileManager.default.removeItem(at: wav)
                errorHint = String(localized: "录音太短，请完整跟读后再试")
                return
            }
            if inDrill {
                replaceRecording(&drillRecordingURL, with: wav)
            } else {
                replaceRecording(&lastRecordingURL, with: wav)
            }
            if inDrill { drillReport = nil } else { reports[item.id] = nil }
            var heardWords: [HeardWord] = []
            var speechPermissionNeeded = false
            var attemptedCohere = false
            if let dir,
               CohereListener.shouldUse(dataDir: dir, lang: lang),
               let decoded = await Task.detached(priority: .userInitiated, operation: { ClonedVoices.decodeAudioFile(wav) }).value {
                attemptedCohere = true
                if let res = try? await CohereListener.transcribeBuffer(
                    dir,
                    samples: decoded.samples,
                    sampleRate: decoded.rate,
                    lang: lang,
                    styleOverride: .verbatim,
                    wordTimestamps: true,
                    vadSplit: false
                ) {
                    heardWords = res.words
                }
            }
            if heardWords.isEmpty {
                let dur = max(1.0, recordedSeconds)
                let res = await Transcriber.words(
                    url: wav,
                    spans: [AudioSpan(t0: 0, t1: dur + 0.5)],
                    lang: lang,
                    offset: 0,
                    punctuated: false,
                    allowPrompt: true,
                    dataDir: dir,
                    vadSplit: false,
                    forceVerbatim: true,
                    allowCohere: !attemptedCohere
                )
                if case let .transcribe(w) = res {
                    heardWords = w
                } else {
                    let status = SFSpeechRecognizer.authorizationStatus()
                    speechPermissionNeeded = (status == .denied || status == .restricted)
                }
            }
            guard attemptToken == token else { return }
            if heardWords.isEmpty {
                errorHint = speechPermissionNeeded
                    ? String(localized: "请在设置里下载 Cohere 2.0 模型，或允许系统语音识别权限")
                    : (isWord
                        ? String(localized: "未识别到清晰发音，再试一次")
                        : String(localized: "未识别到清晰跟读，请靠近麦克风再试"))
                return
            }
            let evaluated = evaluateShadowing(
                referenceText: item.text,
                heardWords: heardWords,
                language: lang,
                referenceDurationSec: (!isWord && (item.durationSec ?? 0) > 0.2) ? item.durationSec : nil
            )
            withAnimation(YYMotion.quick) {
                if inDrill {
                    drillReport = evaluated
                } else {
                    reports[item.id] = evaluated
                    if evaluated.accuracyPct == 100 { pinned.remove(item.id) }
                }
            }
        }
    }

    private func replaceRecording(_ slot: inout URL?, with next: URL) {
        if let old = slot, old != next {
            try? FileManager.default.removeItem(at: old)
        }
        slot = next
    }

    private func clearRecording(_ slot: inout URL?) {
        if let old = slot {
            try? FileManager.default.removeItem(at: old)
            slot = nil
        }
    }

    private func stopPlaybackAndDiscardRecording() {
        attemptToken = UUID()
        requestingMic = false
        analyzing = false
        stopOriginal()
        stopMine()
        recorder.onSilenceStop = nil
        if recorder.recording || recorder.starting {
            let rec = recorder
            Task { await rec.discardAsync() }
        }
    }

    private func cleanupAllMedia() {
        stopPlaybackAndDiscardRecording()
        clearRecording(&lastRecordingURL)
        clearRecording(&drillRecordingURL)
    }
}

private struct ShadowingPracticeHostModifier: ViewModifier {
    @Binding var request: ShadowingPracticeRequest?
    @Environment(\.colorScheme) private var scheme
    @State private var panelHeight: CGFloat = 292

    func body(content: Content) -> some View {
        let pal = ShadowingPalette(dark: scheme == .dark)
        #if os(macOS)
        content.overlay {
            if let active = request {
                ZStack {
                    pal.scrim
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(YYMotion.quick) { request = nil }
                        }
                    ShadowingPracticeSheet(
                        request: active,
                        onClose: { withAnimation(YYMotion.quick) { request = nil } },
                        onHeightChanged: { panelHeight = $0 }
                    )
                    .id(active.id)
                    .frame(maxWidth: 426, maxHeight: panelHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(pal.hairline, lineWidth: 0.75)
                    )
                    .shadow(
                        color: Color.black.opacity(scheme == .dark ? 0.50 : 0.14),
                        radius: 28,
                        y: 14
                    )
                    .padding(24)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    .onExitCommand {
                        withAnimation(YYMotion.quick) { request = nil }
                    }
                }
                .animation(YYMotion.quick, value: panelHeight)
                .zIndex(900)
            }
        }
        #else
        content.sheet(item: $request) { active in
            ShadowingPracticeSheet(
                request: active,
                onClose: { request = nil },
                onHeightChanged: { panelHeight = $0 }
            )
            .id(active.id)
            .presentationDetents([.height(panelHeight + 8), .large])
            .presentationCornerRadius(YYUI.sheetRadius)
            .presentationDragIndicator(.visible)
            .presentationBackground(pal.surface)
        }
        #endif
    }
}

extension View {
    func shadowingPracticeHost(request: Binding<ShadowingPracticeRequest?>) -> some View {
        modifier(ShadowingPracticeHostModifier(request: request))
    }
}

private struct ShadowingLevelBars: View {
    let level: CGFloat
    let tint: Color

    private let weights: [CGFloat] = [0.45, 0.85, 1.0, 0.72, 0.40]

    var body: some View {
        HStack(spacing: 1.8) {
            ForEach(Array(weights.enumerated()), id: \.offset) { _, w in
                Capsule()
                    .fill(tint)
                    .frame(width: 2, height: max(4, min(12, 3.5 + 9.5 * level * w)))
            }
        }
        .frame(height: 12)
        .animation(.easeOut(duration: 0.08), value: level)
    }
}
