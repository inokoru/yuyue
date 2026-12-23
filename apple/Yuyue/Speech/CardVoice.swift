import AVFoundation
import Foundation
import YuyueCore

nonisolated enum CardVoiceError: LocalizedError {
    case cloudCloneRequired
    case synthesisFailed

    var errorDescription: String? {
        switch self {
        case .cloudCloneRequired:
            String(localized: "参考声音卡已保存在本机，连接 ElevenLabs 或 Fish Audio 后即可克隆朗读")
        case .synthesisFailed:
            String(localized: "该参考声音卡合成失败，请重试或切换其他声音")
        }
    }
}

/// 通用参考声音卡（`VoiceCard`）：保存 6–10 秒干净参考音频与原文转写，
/// 供 ElevenLabs 云端克隆、零样本云引擎及有声剧角色参考音复用。
nonisolated struct CardVoice: Voice {
    let card: VoiceCard
    var bookID: String? = nil

    var id: String { card.id }
    var name: String { card.name }

    var qualityName: String? {
        switch card.origin {
        case .cloned: String(localized: "参考音色")
        default: nil
        }
    }

    var isOffline: Bool { false }

    var effectiveBookID: String? {
        if let bookID { return bookID }
        if case let .designed(book, _) = card.origin { return book }
        return nil
    }

    func speaks(_ language: String) -> Bool {
        Self.supportsLanguage(language)
    }

    /// 离线基础与参考卡默认支持中、英双语（`zh*` / `cmn*` / `en*`）。
    static func supportsLanguage(_ language: String) -> Bool {
        let t = language.replacingOccurrences(of: "_", with: "-").lowercased()
        return t == "zh" || t.hasPrefix("zh-") || t == "cmn" || t.hasPrefix("cmn-")
            || t == "en" || t.hasPrefix("en-")
    }

    static func canonicalLanguage(_ language: String) -> String {
        let t = language.replacingOccurrences(of: "_", with: "-").lowercased()
        return (t == "en" || t.hasPrefix("en-")) ? "en" : "zh"
    }

    static func inferLanguage(from text: String, fallback: String) -> String {
        if !fallback.isEmpty, supportsLanguage(fallback) {
            return canonicalLanguage(fallback)
        }
        let hasCJK = text.unicodeScalars.contains { (0x4E00 ... 0x9FFF).contains($0.value) || (0x3400 ... 0x4DBF).contains($0.value) }
        if hasCJK { return "zh" }
        let hasLatin = text.unicodeScalars.contains { ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) }
        if hasLatin { return "en" }
        return canonicalLanguage(fallback.isEmpty ? "zh" : fallback)
    }

    /// 供声音列表展示的一行简短描述（性别 · 年龄 · 标签 / 已录语气档数）。
    var summaryLine: String {
        switch card.origin {
        case .cloned:
            let extra = card.clips.filter { $0.style != .neutral }.count
            return extra > 0
                ? String(localized: "参考音 · 已录 \(extra + 1) 档语气")
                : String(localized: "参考音 · 平常语气")
        case .designed:
            var parts: [String] = [String(localized: "本书角色")]
            if let g = Self.genderLabel(card.gender) { parts.append(g) }
            if let a = Self.ageLabel(card.age) { parts.append(a) }
            return parts.joined(separator: " · ")
        case .builtin:
            var parts: [String] = []
            if let g = Self.genderLabel(card.gender) { parts.append(g) }
            if let a = Self.ageLabel(card.age) { parts.append(a) }
            if !card.tags.isEmpty {
                parts.append(card.tags.joined(separator: String(localized: "、")))
            }
            return parts.joined(separator: " · ")
        }
    }

    static func genderLabel(_ gender: CharacterGender) -> String? {
        switch gender {
        case .m: String(localized: "男")
        case .f: String(localized: "女")
        case .unknown: nil
        }
    }

    static func ageLabel(_ age: CharacterAge) -> String? {
        switch age {
        case .child: String(localized: "童声")
        case .teen: String(localized: "少年")
        case .young: String(localized: "青年")
        case .middle: String(localized: "中年")
        case .old: String(localized: "老年")
        case .unknown: nil
        }
    }

    func render(_ text: String, language: String) async throws -> Speech? {
        try await render(text, language: language, acting: nil)
    }

    func render(_ text: String, language: String, acting: VoiceActing?) async throws -> Speech? {
        guard text.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else {
            return nil
        }
        if let cloned = ClonedVoices.find(card.id), cloned.isReady {
            return try await cloned.render(text, language: language, acting: acting)
        }
        // Universal VoiceCard zero-shot L2 synthesis via Fish Audio when configured.
        if CloudVoice.Provider.fish.isSetUp,
           let core = LiveVoiceModel.context?.core,
           let ref = Self.referenceWavAndText(core: core, bookID: effectiveBookID, cardID: card.id) {
            let (audioData, ext) = try await CloudVoice.fetchFishZeroShot(
                text: text,
                referenceWav: ref.wav,
                referenceText: ref.text,
                acting: CloudVoice.Acting.from(acting)
            )
            return try CloudVoice.decode(audioData, ext: ext)
        }
        throw CardVoiceError.cloudCloneRequired
    }

    /// Materializes a 24 kHz mono WAV + transcript from any saved `VoiceCard` for L2/L3 zero-shot cloning.
    nonisolated static func referenceWavAndText(
        core: YuyueCore,
        bookID: String?,
        cardID: String
    ) -> (wav: Data, text: String)? {
        guard let clip = core.cardClipResolved(bookId: bookID, id: cardID, style: .neutral),
              !clip.file.isEmpty,
              let samples = try? core.cardDecodeClip(path: clip.file, targetRate: 24_000),
              !samples.isEmpty else {
            return nil
        }
        var pcm = Data(capacity: samples.count * 2)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            var v = Int16(clamped * 32767.0).littleEndian
            withUnsafeBytes(of: &v) { pcm.append(contentsOf: $0) }
        }
        return (CloudVoice.wav(pcm: pcm, rate: 24_000), clip.text)
    }

    /// 录音刚完成时回放刚录好的参考音频，便于用户确认人声清晰度。
    @concurrent static func previewReference(
        path: String,
        refText: String,
        refLang: String,
        text: String,
        language: String
    ) async throws -> Speech? {
        let _ = (refText, refLang, text, language)
        guard let decoded = ClonedVoices.decodeAudioFile(URL(filePath: path)),
              !decoded.samples.isEmpty else {
            return nil
        }
        return speech(from: decoded.samples, sampleRate: Double(decoded.rate))
    }

    static func speech(from samples: [Float], sampleRate: Double) -> Speech? {
        guard !samples.isEmpty,
              let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)) else {
            return nil
        }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress, let dst = buf.floatChannelData?[0] {
                dst.update(from: base, count: samples.count)
            }
        }
        return Speech.make(from: [buf])
    }
}
