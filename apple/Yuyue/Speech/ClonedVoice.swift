import AVFoundation
import Foundation
import YuyueCore

/// 克隆声音：保存本机参考声音卡（`VoiceCard`，6–10s 干净 WAV + 原文转写），并支持 ElevenLabs 云端即时克隆朗读。
nonisolated struct ClonedVoice: Voice {
    nonisolated struct Meta: Codable, Sendable {
        var id: String
        var name: String
        var created: Date
        /// 录音念的文字。
        var text: String?
        var seconds: Double
        /// ElevenLabs 侧的 voice_id（开启“使用 ElevenLabs 朗读”时创建）。
        var remote: String?
        var engine: String?
        var useElevenLabs: Bool?
    }

    let meta: Meta
    var id: String { meta.id }
    var name: String { meta.name }
    var qualityName: String? { String(localized: "克隆") }
    var isOffline: Bool { false }
    /// ElevenLabs 云端克隆是否已就绪。
    var isReady: Bool { meta.remote != nil && CloneEngine.available }

    func speaks(_ language: String) -> Bool { true }

    func render(_ text: String, language: String) async throws -> Speech? {
        try await render(text, language: language, acting: nil)
    }

    func render(_ text: String, language: String, acting: VoiceActing?) async throws -> Speech? {
        guard let remote = meta.remote else { throw CloneEngine.Failure.notReady }
        return try await CloudVoice(provider: .elevenlabs, voiceID: remote, name: name, language: nil)
            .render(text, language: language, acting: acting)
    }
}

/// 列表与详情页展示的一条克隆声音项（合并本机 `VoiceCard` 与可选 ElevenLabs `Meta`）。
nonisolated struct ClonedEntry: Identifiable, Sendable {
    var id: String
    var name: String
    var card: VoiceCard
    var meta: ClonedVoice.Meta?

    var isPlayable: Bool {
        if ClonedVoices.hasLocalNeuTtsVoice(id) && NeuTtsModel.isReadyToSpeak { return true }
        if let meta, meta.remote != nil, CloneEngine.available { return true }
        if CloudVoice.Provider.fish.isSetUp { return true }
        return false
    }

    var useElevenLabs: Bool {
        meta?.useElevenLabs ?? false
    }

    var subtitle: String {
        if ClonedVoices.hasLocalNeuTtsVoice(id) && NeuTtsModel.isReadyToSpeak {
            return String(localized: "NeuTTS 本地离线克隆")
        }
        if let meta, meta.remote != nil, CloneEngine.available {
            return "ElevenLabs"
        }
        let extra = card.clips.filter { $0.style != .neutral }.count
        if extra > 0 {
            return String(localized: "参考音频已保存（\(extra + 1) 档语气）· 连接云端克隆后可朗读")
        }
        return String(localized: "参考音频已保存 · 连接云端克隆后可朗读")
    }
}

enum ClonedVoices {
    nonisolated static let changed = Notification.Name("yuyue.clonedVoicesChanged")

    nonisolated static var dir: URL {
        if let ctx = LiveVoiceModel.context {
            return ctx.dataDir.appending(path: "clones", directoryHint: .isDirectory)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Yuyue", directoryHint: .isDirectory)
            .appending(path: "clones", directoryHint: .isDirectory)
    }

    nonisolated static func folder(_ id: String) -> URL { dir.appending(path: id, directoryHint: .isDirectory) }
    nonisolated static func metaURL(_ id: String) -> URL { folder(id).appending(path: "meta.json") }
    nonisolated static func neuttsVoiceURL(_ id: String) -> URL { folder(id).appending(path: "neutts.mtv") }

    nonisolated static func hasLocalNeuTtsVoice(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: neuttsVoiceURL(id).path(percentEncoded: false))
    }

    /// 使用本机 NeuTTS 语音编码器将参考声音卡的 `neutral.wav` 编译为离线 `.mtv` 音色文件。
    @concurrent static func compileNeuTtsVoice(for id: String, dataDir: URL) async throws -> [NeuTtsVoiceWarning] {
        guard NeuTtsModel.installed(dataDir), NeuTtsModel.encoderInstalled(dataDir) else {
            throw NeuTtsModelError.notInstalled
        }
        let wavURL = folder(id).appending(path: "neutral.wav")
        guard let decoded = decodeAudioFile(wavURL) else {
            throw NeuTtsModelError.voiceFileMissing
        }
        let card = LiveVoiceModel.context?.core.cardFind(bookId: nil, id: id)
        let meta = find(id)?.meta
        let transcript = card?.clips.first(where: { $0.style == .neutral })?.text
            ?? meta?.text
            ?? ""
        let lang = card?.lang ?? "zh"
        let outURL = neuttsVoiceURL(id)
        let warnings = try await NeuTtsEngineHost.shared.createVoice(
            dataDir: dataDir,
            samples: decoded.samples,
            sampleRate: decoded.rate,
            transcript: transcript,
            lang: lang,
            outPath: outURL.path(percentEncoded: false)
        )
        await MainActor.run {
            NotificationCenter.default.post(name: changed, object: nil)
        }
        return warnings
    }

    nonisolated private static let cache = Mutex<[ClonedVoice]?>(nil)
    nonisolated(unsafe) private static let cacheInvalidator: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: changed, object: nil, queue: nil
    ) { _ in
        ClonedVoices.cache.withLock { $0 = nil }
    }

    nonisolated static func all() -> [ClonedVoice] {
        _ = cacheInvalidator
        return cache.withLock { slot in
            if let slot { return slot }
            let ids = (try? FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))) ?? []
            let loaded = ids.compactMap { id -> ClonedVoice? in
                guard let data = try? Data(contentsOf: metaURL(id)),
                      let meta = try? JSONDecoder().decode(ClonedVoice.Meta.self, from: data) else { return nil }
                return ClonedVoice(meta: meta)
            }
            .sorted { $0.meta.created > $1.meta.created }
            slot = loaded
            return loaded
        }
    }

    nonisolated static func find(_ id: String) -> ClonedVoice? {
        all().first { $0.meta.id == id }
    }

    nonisolated static func resolveVoice(_ id: String, bookID: String? = nil) -> (any Voice)? {
        let meta = find(id)?.meta
        let card = LiveVoiceModel.context?.core.cardFind(bookId: bookID, id: id)
        if hasLocalNeuTtsVoice(id), NeuTtsModel.isReadyToSpeak {
            let name = card?.name ?? meta?.name ?? id
            let transcript = card?.clips.first(where: { $0.style == .neutral })?.text ?? meta?.text ?? ""
            let lang = card?.lang ?? "zh"
            return NeuTtsClonedVoice(
                id: id,
                name: name,
                voiceURL: neuttsVoiceURL(id),
                transcript: transcript,
                voiceLang: lang
            )
        }
        if let meta, meta.remote != nil, CloneEngine.available {
            return ClonedVoice(meta: meta)
        }
        if let card {
            return CardVoice(card: card, bookID: bookID)
        }
        return meta.map(ClonedVoice.init)
    }

    /// 合并核心里的参考声音卡（含跨设备同步过来的）与本地 ElevenLabs `meta.json`。
    nonisolated static func entries() -> [ClonedEntry] {
        let cards = LiveVoiceModel.context?.core.cardsCloned() ?? []
        let metas = Dictionary(uniqueKeysWithValues: all().map { ($0.meta.id, $0.meta) })
        return cards.map { ClonedEntry(id: $0.id, name: $0.name, card: $0, meta: metas[$0.id]) }
    }

    /// 新建本机参考声音卡（保存 6–10s 干净 WAV 与原文转写，供云端克隆或有声剧角色参考音复用）。
    static func saveLocalCard(
        core: YuyueCore,
        dataDir: URL,
        existingID: String? = nil,
        samples: [Float],
        rate: UInt32,
        text: String,
        lang: String,
        name: String
    ) async throws -> VoiceCard {
        let _ = dataDir
        let id = existingID ?? ("cloned." + UUID().uuidString.lowercased())
        let dstDir = folder(id)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
        let wavPath = dstDir.appending(path: "neutral.wav").path(percentEncoded: false)
        let secs = try core.cardWriteWav(path: wavPath, samples: samples, rate: rate)

        let prepared = (try? core.cardDecodeClip(path: wavPath, targetRate: 24_000)) ?? samples
        let gender = core.speakerVoiceGender(samples: prepared, rate: 24_000)
        let existing = core.cardFind(bookId: nil, id: id)
        var clips = existing?.clips.filter { $0.style != .neutral } ?? []
        clips.insert(CardClip(style: .neutral, file: "neutral.wav", text: text, seconds: secs), at: 0)

        let card = VoiceCard(
            id: id,
            name: name,
            gender: gender,
            age: existing?.age ?? .unknown,
            tags: existing?.tags ?? [],
            lang: CardVoice.canonicalLanguage(lang),
            origin: .cloned,
            clips: clips,
            description: "",
            version: (existing?.version ?? 0) + 1,
            narrator: false,
            rate: 0,
            embedding: [],
            sync: existing?.sync ?? false
        )
        let saved = try core.cardSave(bookId: nil, card: card, sourceDir: dstDir.path(percentEncoded: false))
        var meta = find(id)?.meta ?? ClonedVoice.Meta(id: id, name: name, created: Date(), text: text, seconds: Double(secs))
        meta.name = name
        meta.text = text
        meta.seconds = Double(secs)
        try? write(meta)
        await MainActor.run {
            NotificationCenter.default.post(name: changed, object: nil)
        }
        return saved
    }

    /// 在参考声音卡详情里补录或重录某一档语气。
    static func saveStyleClip(
        core: YuyueCore,
        dataDir: URL,
        card: VoiceCard,
        style: CardStyle,
        samples: [Float],
        rate: UInt32,
        text: String
    ) async throws -> VoiceCard {
        let _ = dataDir
        let dstDir = folder(card.id)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
        let fileName = Self.styleFileName(style)
        let wavPath = dstDir.appending(path: fileName).path(percentEncoded: false)
        let secs = try core.cardWriteWav(path: wavPath, samples: samples, rate: rate)

        var updated = card
        updated.clips.removeAll { $0.style == style }
        if style == .neutral {
            updated.clips.insert(CardClip(style: .neutral, file: fileName, text: text, seconds: secs), at: 0)
        } else {
            updated.clips.append(CardClip(style: style, file: fileName, text: text, seconds: secs))
        }
        updated.version += 1
        let saved = try core.cardSave(bookId: nil, card: updated, sourceDir: dstDir.path(percentEncoded: false))
        await MainActor.run {
            NotificationCenter.default.post(name: changed, object: nil)
        }
        return saved
    }

    nonisolated static func styleFileName(_ style: CardStyle) -> String {
        switch style {
        case .neutral: "neutral.wav"
        case .joy: "joy.wav"
        case .anger: "anger.wav"
        case .sad: "sad.wav"
        case .tense: "tense.wav"
        case .soft: "soft.wav"
        case .shout: "shout.wav"
        }
    }

    static func setSync(_ card: VoiceCard, _ sync: Bool, core: YuyueCore) throws -> VoiceCard {
        var updated = card
        updated.sync = sync
        let saved = try core.cardSave(bookId: nil, card: updated, sourceDir: folder(card.id).path(percentEncoded: false))
        NotificationCenter.default.post(name: changed, object: nil)
        return saved
    }

    /// 切换“使用 ElevenLabs 朗读”；打开且尚无 `remote` 时上传参考音创建。
    static func setUseElevenLabs(id: String, name: String, on: Bool) async throws -> ClonedVoice.Meta {
        var meta = find(id)?.meta ?? ClonedVoice.Meta(id: id, name: name, created: Date(), text: nil, seconds: 8)
        meta.name = name
        if on, meta.remote == nil {
            let wav = folder(id).appending(path: "neutral.wav")
            meta.remote = try await CloneEngine.make(name: name, sample: wav)
            meta.engine = CloneEngine.name
        }
        meta.useElevenLabs = on
        try write(meta)
        await MainActor.run {
            NotificationCenter.default.post(name: changed, object: nil)
        }
        return meta
    }

    static func renameCard(id: String, to newName: String, core: YuyueCore) throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if var card = core.cardFind(bookId: nil, id: id) {
            card.name = trimmed
            _ = try core.cardSave(bookId: nil, card: card, sourceDir: folder(id).path(percentEncoded: false))
        }
        if var meta = find(id)?.meta {
            meta.name = trimmed
            try write(meta)
        }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func deleteCard(id: String, core: YuyueCore) {
        try? core.cardDelete(bookId: nil, cardId: id)
        try? FileManager.default.removeItem(at: folder(id))
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func rename(_ voice: ClonedVoice, to name: String) throws {
        if let ctx = LiveVoiceModel.context {
            try renameCard(id: voice.id, to: name, core: ctx.core)
        } else {
            var meta = voice.meta
            meta.name = name
            try write(meta)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    static func delete(_ voice: ClonedVoice) {
        if let ctx = LiveVoiceModel.context {
            deleteCard(id: voice.id, core: ctx.core)
        } else {
            try? FileManager.default.removeItem(at: folder(voice.id))
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// 解码本地任意受系统支持的音频文件（m4a / wav / mp3 / caf）为单声道 `[Float]` 与采样率。
    nonisolated static func decodeAudioFile(_ url: URL) -> (samples: [Float], rate: UInt32)? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let format = file.processingFormat
        let count = AVAudioFrameCount(file.length)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              (try? file.read(into: buffer)) != nil,
              buffer.frameLength > 0,
              let chData = buffer.floatChannelData else { return nil }
        let n = Int(buffer.frameLength)
        let channels = Int(format.channelCount)
        if channels == 1 {
            return (Array(UnsafeBufferPointer(start: chData[0], count: n)), UInt32(format.sampleRate))
        }
        var mono = [Float](repeating: 0, count: n)
        for c in 0 ..< channels {
            let p = chData[c]
            for i in 0 ..< n { mono[i] += p[i] }
        }
        let inv = 1.0 / Float(channels)
        for i in 0 ..< n { mono[i] *= inv }
        return (mono, UInt32(format.sampleRate))
    }

    nonisolated private static func write(_ meta: ClonedVoice.Meta) throws {
        try FileManager.default.createDirectory(at: folder(meta.id), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        try encoder.encode(meta).write(to: metaURL(meta.id), options: .atomic)
    }
}

/// ElevenLabs 云端即时克隆（可选开启）。
nonisolated enum CloneEngine {
    enum Failure: LocalizedError {
        case notReady
        case engine(String)

        var errorDescription: String? {
            switch self {
            case .notReady: String(localized: "该参考音色尚未绑定云端克隆，请在设置中连接 ElevenLabs 后开启")
            case .engine(let m): m
            }
        }
    }

    static let name = "ElevenLabs"
    static var available: Bool { CloudVoice.Provider.elevenlabs.key != nil }

    static func make(name: String, sample: URL) async throws -> String {
        guard let key = CloudVoice.Provider.elevenlabs.key else { throw Failure.notReady }
        let boundary = "yuyue-" + UUID().uuidString
        let isWav = sample.pathExtension.lowercased() == "wav"
        let fileName = isWav ? "sample.wav" : "sample.m4a"
        let mime = isWav ? "audio/wav" : "audio/mp4"
        var body = Data()
        func field(_ k: String, _ v: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n".utf8))
        }
        field("name", "语阅 · \(name)")
        field("remove_background_noise", "true")
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"files\"; filename=\"\(fileName)\"\r\nContent-Type: \(mime)\r\n\r\n".utf8))
        body.append(try Data(contentsOf: sample))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/voices/add")!)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "xi-api-key")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 60
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(code) else { throw CloudVoice.failure(.elevenlabs, code, data) }
        guard let id = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["voice_id"] as? String else {
            throw Failure.engine(String(localized: "ElevenLabs 未返回音频数据，请稍后重试"))
        }
        return id
    }
}
