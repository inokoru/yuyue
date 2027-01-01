@preconcurrency import AVFoundation
import Foundation
import YuyueCore

/// Whole-chapter 1-Pass streaming speaker attribution worker + native multi-voice playback coordinator.
///
/// - Whole-chapter attribution by default (up to ~5500 chars / 75 quotes per chunk) with `FIX`
///   backtracking and 5-dimension character `voice_persona`, then prefetches the next chapter.
/// - Works with ANY native Yuyue voice (Edge, Cloud L2 director engines, Kokoro, Cloned, System).
/// - Passes full `VoiceActing` (`direction`, `mood`, `utteranceKind`, `voicePersona`, `prevContext`)
///   straight through to TTS engines and finishes each segment with 1ms Rust DSP polish + inner-thought EQ.
@MainActor @Observable final class CastScriptWorker {
    static let shared = CastScriptWorker()

    /// Posted whenever a chunk is attributed, a line speaker is edited, or cast config changes.
    static let updated = Notification.Name("yuyue.castUpdated")

    enum State: Equatable {
        case idle
        case running(section: UInt32, done: Int, total: Int, appliedQuotes: Int = 0, totalQuotes: Int = 0)
        case stopped(String)
    }

    private(set) var states: [String: State] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var prefetchTasks: [String: Task<Void, Never>] = [:]
    private var checkingBooks: Set<String> = []
    private var failedSections: Set<String> = []
    private var authBlocked = false

    /// Companion LLM config suitable for 1-Pass cloud attribution (online-only; never Apple on-device).
    static var llmConfig: CompanionConfig? {
        let c = CompanionConfig.current
        return c.provider.kind != .apple && c.isReady ? c : nil
    }

    func state(for bookID: String) -> State {
        states[bookID] ?? .idle
    }

    func isRunning(for bookID: String) -> Bool {
        if case .running = states[bookID] { return true }
        return false
    }

    /// Pure gating predicate shared by auto-attribution & unit tests.
    nonisolated static func shouldAutoAttribute(
        hasDialogue: Bool,
        doneChunks: UInt32,
        totalChunks: UInt32,
        alreadyFailed: Bool,
        authBlocked: Bool
    ) -> Bool {
        hasDialogue && totalChunks > 0 && doneChunks < totalChunks && !alreadyFailed && !authBlocked
    }

    private static func sectionKey(bookID: String, section: UInt32) -> String {
        "\(bookID)::\(section)"
    }

    /// Clears automatic-attribution failure cooldown (e.g. after user updates Companion settings or retries manually).
    func resetCooldown(bookID: String? = nil) {
        authBlocked = false
        if let bookID {
            let prefix = "\(bookID)::"
            failedSections = failedSections.filter { !$0.hasPrefix(prefix) }
        } else {
            failedSections.removeAll()
        }
    }

    /// Ensures `section` (and optionally `section + 1` once `section` is complete) is attributed in
    /// the background without interrupting playback or repeatedly retrying failed requests.
    func ensureAttributed(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        prefetchNext: Bool = true,
        userInitiated: Bool = false
    ) {
        if userInitiated {
            resetCooldown(bookID: bookID)
        }
        guard Self.llmConfig != nil, !authBlocked else { return }
        guard tasks[bookID] == nil, !checkingBooks.contains(bookID) else { return }
        checkingBooks.insert(bookID)
        Task { [weak self] in
            defer { self?.checkingBooks.remove(bookID) }
            let check = await Self.inspectAttributionTarget(core: core, bookID: bookID, section: section, prefetchNext: prefetchNext)
            guard let self, self.tasks[bookID] == nil, !self.authBlocked else { return }
            if let cur = check.current,
               Self.shouldAutoAttribute(
                   hasDialogue: cur.hasDialogue,
                   doneChunks: cur.doneChunks,
                   totalChunks: cur.totalChunks,
                   alreadyFailed: self.failedSections.contains(Self.sectionKey(bookID: bookID, section: section)),
                   authBlocked: self.authBlocked
               ) {
                self.attributeSection(core: core, bookID: bookID, section: section, prefetchNext: prefetchNext, userInitiated: userInitiated)
                return
            }
            if prefetchNext, let nextSec = check.nextSection, let nextSt = check.nextStatus,
               Self.shouldAutoAttribute(
                   hasDialogue: nextSt.hasDialogue,
                   doneChunks: nextSt.doneChunks,
                   totalChunks: nextSt.totalChunks,
                   alreadyFailed: self.failedSections.contains(Self.sectionKey(bookID: bookID, section: nextSec)),
                   authBlocked: self.authBlocked
               ) {
                self.attributeSection(core: core, bookID: bookID, section: nextSec, prefetchNext: false, userInitiated: false, silent: true)
            }
        }
    }

    /// Starts 1-Pass chapter attribution for `section` (and optionally prefetches `section + 1`).
    func attributeSection(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        prefetchNext: Bool = true,
        userInitiated: Bool = true,
        silent: Bool = false
    ) {
        if case .running(let cur, _, _, _, _) = states[bookID], cur == section, tasks[bookID] != nil {
            return
        }
        if userInitiated {
            resetCooldown(bookID: bookID)
        }
        guard let config = Self.llmConfig else {
            if !silent {
                #if os(macOS)
                states[bookID] = .stopped(String(localized: "尚未配置大模型，请在「设置 · 书伴」中添加服务商；当前仍可用双声模式"))
                #else
                states[bookID] = .stopped(String(localized: "尚未配置大模型，请在「我的 › 书伴」中添加服务商；当前仍可用双声模式"))
                #endif
            }
            return
        }

        tasks[bookID]?.cancel()
        tasks[bookID] = Task { [weak self] in
            guard let self else { return }
            let ok = await self.runAttribution(core: core, bookID: bookID, section: section, config: config, silent: silent)
            if ok, prefetchNext, !Task.isCancelled, !self.authBlocked {
                let nextSec = await Self.nextTextSection(core: core, bookID: bookID, after: section)
                if let nextSec, !self.failedSections.contains(Self.sectionKey(bookID: bookID, section: nextSec)) {
                    _ = await self.runAttribution(core: core, bookID: bookID, section: nextSec, config: config, silent: true)
                }
            }
            self.tasks[bookID] = nil
        }
    }

    func cancel(bookID: String) {
        tasks[bookID]?.cancel()
        tasks[bookID] = nil
        states[bookID] = .idle
    }

    @discardableResult
    private func runAttribution(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        config: CompanionConfig,
        silent: Bool = false
    ) async -> Bool {
        let key = Self.sectionKey(bookID: bookID, section: section)
        while !Task.isCancelled {
            let prompt = await Self.nextPrompt(core: core, bookID: bookID, section: section)
            guard let prompt else {
                failedSections.remove(key)
                if !silent { states[bookID] = .idle }
                return true
            }
            if !silent {
                states[bookID] = .running(
                    section: section,
                    done: Int(prompt.chunkIndex),
                    total: max(1, Int(prompt.totalChunks)),
                    appliedQuotes: 0,
                    totalQuotes: 0
                )
            }
            let chunkIndex = prompt.chunkIndex
            let totalChunks = max(1, Int(prompt.totalChunks))
            let flusher = CastStreamFlusher(
                core: core,
                bookID: bookID,
                section: section,
                chunkIndex: chunkIndex
            ) { [weak self] res in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if !silent {
                        self.states[bookID] = .running(
                            section: section,
                            done: Int(chunkIndex),
                            total: totalChunks,
                            appliedQuotes: Int(res.appliedQuotes),
                            totalQuotes: Int(res.totalQuotes)
                        )
                    }
                    NotificationCenter.default.post(name: Self.updated, object: bookID)
                }
            }
            do {
                let text = try await Self.askFastLLM(config: config, prompt: prompt) { cumulative in
                    Task { await flusher.offer(cumulative) }
                }
                await flusher.drain()
                _ = await Self.applyLines(
                    core: core,
                    bookID: bookID,
                    section: section,
                    chunkIndex: chunkIndex,
                    text: text,
                    isFinal: true
                )
                failedSections.remove(key)
                authBlocked = false
                NotificationCenter.default.post(name: Self.updated, object: bookID)
            } catch CompanionError.badKey {
                authBlocked = true
                if !silent {
                    #if os(macOS)
                    states[bookID] = .stopped(String(localized: "密钥无效或已过期，请在「设置 · 书伴」中重新填写"))
                    #else
                    states[bookID] = .stopped(String(localized: "密钥无效或已过期，请在「我的 › 书伴」中重新填写"))
                    #endif
                }
                return false
            } catch CompanionError.noCredit {
                authBlocked = true
                if !silent { states[bookID] = .stopped(String(localized: "账户余额不足，请检查服务商余额")) }
                return false
            } catch CompanionError.budgetExceeded(let detail) {
                authBlocked = true
                if !silent {
                    states[bookID] = .stopped(CompanionError.budgetExceeded(detail).errorDescription ?? String(localized: "已达到今日用量上限"))
                }
                return false
            } catch is CancellationError {
                return false
            } catch {
                failedSections.insert(key)
                if !silent { states[bookID] = .stopped(Companion.message(for: error)) }
                return false
            }
        }
        return false
    }

    @concurrent nonisolated private static func inspectAttributionTarget(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        prefetchNext: Bool
    ) async -> (current: CastSectionStatus?, nextSection: UInt32?, nextStatus: CastSectionStatus?) {
        let cur = try? core.castSectionStatus(bookId: bookID, section: section)
        guard prefetchNext else { return (cur, nil, nil) }
        guard let nextSec = nextTextSectionSync(core: core, bookID: bookID, after: section) else {
            return (cur, nil, nil)
        }
        let nextSt = try? core.castSectionStatus(bookId: bookID, section: nextSec)
        return (cur, nextSec, nextSt)
    }

    @concurrent nonisolated private static func nextTextSection(
        core: YuyueCore,
        bookID: String,
        after section: UInt32
    ) async -> UInt32? {
        nextTextSectionSync(core: core, bookID: bookID, after: section)
    }

    private nonisolated static func nextTextSectionSync(
        core: YuyueCore,
        bookID: String,
        after section: UInt32
    ) -> UInt32? {
        guard let sections = try? core.book(id: bookID).sections else { return nil }
        let start = Int(section) + 1
        guard start < sections.count else { return nil }
        for idx in start ..< sections.count {
            let s = sections[idx]
            if s.linear && s.kind == .text {
                return UInt32(idx)
            }
        }
        return nil
    }

    @concurrent nonisolated private static func nextPrompt(
        core: YuyueCore,
        bookID: String,
        section: UInt32
    ) async -> CastChunkPrompt? {
        (try? core.castNextChunkPrompt(bookId: bookID, section: section)) ?? nil
    }

    @concurrent nonisolated private static func applyLines(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        chunkIndex: UInt32,
        text: String,
        isFinal: Bool
    ) async -> CastApplyResult? {
        try? core.castApplyChunkLines(
            bookId: bookID,
            section: section,
            chunkIndex: chunkIndex,
            text: text,
            isFinal: isFinal
        )
    }

    private static func askFastLLM(
        config: CompanionConfig,
        prompt: CastChunkPrompt,
        onStream: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        var wait: UInt64 = 2
        for attempt in 0 ..< 3 {
            do {
                return try await Companion.answer(
                    config,
                    system: prompt.systemPrompt,
                    prompt: prompt.userPrompt,
                    maxTokens: Int(prompt.maxOutputTokens),
                    cachePrefixLen: Int(prompt.cachePrefixLen),
                    fast: true,
                    source: .drama,
                    onStream: onStream
                )
            } catch where attempt < 2 && worthRetrying(error) {
                try await Task.sleep(nanoseconds: wait * 1_000_000_000)
                wait *= 2
            }
        }
        throw CompanionError.busy
    }

    private static func worthRetrying(_ error: Error) -> Bool {
        if case CompanionError.busy = error { return true }
        guard let e = error as? URLError else { return false }
        return [.networkConnectionLost, .timedOut, .cannotConnectToHost, .notConnectedToInternet].contains(e.code)
    }

    // MARK: - Universal Native Voice Slot Catalog

    /// Curated Edge Free Troupe defaults (Chinese & English) when user picks "Edge 免费剧团".
    nonisolated static let defaultEdgeZhSlots: [CastVoiceSlot] = [
        CastVoiceSlot(id: "cloud.edge.zh-CN-YunxiNeural", gender: .m, age: .young),
        CastVoiceSlot(id: "cloud.edge.zh-CN-YunjianNeural", gender: .m, age: .middle),
        CastVoiceSlot(id: "cloud.edge.zh-CN-YunyangNeural", gender: .m, age: .middle),
        CastVoiceSlot(id: "cloud.edge.zh-CN-YunxiaNeural", gender: .m, age: .teen),
        CastVoiceSlot(id: "cloud.edge.zh-CN-XiaoxiaoNeural", gender: .f, age: .young),
        CastVoiceSlot(id: "cloud.edge.zh-CN-XiaoyiNeural", gender: .f, age: .teen),
        CastVoiceSlot(id: "cloud.edge.zh-CN-liaoning-XiaobeiNeural", gender: .f, age: .middle),
        CastVoiceSlot(id: "cloud.edge.zh-CN-shaanxi-XiaoniNeural", gender: .f, age: .young),
    ]

    nonisolated static let defaultEdgeEnSlots: [CastVoiceSlot] = [
        CastVoiceSlot(id: "cloud.edge.en-US-AndrewNeural", gender: .m, age: .young),
        CastVoiceSlot(id: "cloud.edge.en-US-BrianNeural", gender: .m, age: .middle),
        CastVoiceSlot(id: "cloud.edge.en-US-ChristopherNeural", gender: .m, age: .old),
        CastVoiceSlot(id: "cloud.edge.en-US-AriaNeural", gender: .f, age: .young),
        CastVoiceSlot(id: "cloud.edge.en-US-JennyNeural", gender: .f, age: .young),
        CastVoiceSlot(id: "cloud.edge.en-US-EmmaNeural", gender: .f, age: .middle),
    ]

    /// Builds the available `[CastVoiceSlot]` list from native Yuyue voices (L2 cloud director
    /// engines, offline Kokoro, playable ElevenLabs clones, and Edge free troupe defaults).
    @MainActor
    static func voiceSlots(
        core: YuyueCore,
        dataDir: URL,
        language: String,
        bookID: String,
        preset: String
    ) -> [CastVoiceSlot] {
        let _ = (dataDir, bookID)
        var out: [CastVoiceSlot] = []
        var seen = Set<String>()

        func appendUnique(_ slot: CastVoiceSlot) {
            if seen.insert(slot.id).inserted {
                out.append(slot)
            }
        }

        let isEnglish = language.lowercased().hasPrefix("en")

        // 1. Configured Cloud voices (prioritize L2 acting-capable engines first when preset == "cloud_director").
        let cloudAll = CloudVoice.all()
        let directorFirst: [CloudVoice] = if preset == "cloud_director" {
            cloudAll.sorted { a, b in
                Self.directorRank(a.provider) < Self.directorRank(b.provider)
            }
        } else {
            cloudAll
        }
        for cv in directorFirst {
            if let vLang = cv.language, !SpokenLanguage.matches(vLang, language) { continue }
            let g = parseGenderTag(cv.gender)
            if g != .unknown {
                appendUnique(CastVoiceSlot(id: cv.id, gender: g, age: parseAgeTag(cv.age)))
            }
        }

        // 2. Offline NeuTTS Mini 1 & Pokka 1.1 built-in voices (structured gender from Core catalog).
        if NeuTtsModel.isReadyToSpeak, NeuTtsModel.supportsLanguage(language) {
            for nv in NeuTtsModel.builtinVoices(for: language) {
                appendUnique(CastVoiceSlot(id: nv.id, gender: nv.spec.gender, age: .young))
            }
        }
        if let activeTier = PokkaModel.activeTier, PokkaModel.supportsLanguage(language, tier: activeTier) {
            for pv in PokkaModel.builtinVoices(for: language, tier: activeTier) {
                appendUnique(CastVoiceSlot(id: pv.id, gender: pv.spec.gender, age: .young))
            }
        }
        if MiliModel.isInstalled, MiliModel.supportsLanguage(language) {
            for mv in MiliModel.builtinVoices(for: language) {
                appendUnique(CastVoiceSlot(id: mv.id, gender: mv.spec.gender, age: .young))
            }
        }

        // 3. Offline Kokoro speakers (structured gender directly from Core catalog).
        if KokoroModel.isInstalled {
            for kv in KokoroModel.builtinVoices(for: language) {
                appendUnique(CastVoiceSlot(id: kv.id, gender: kv.speaker.gender, age: .young))
            }
        }

        // 4. Playable cloned voices (NeuTTS local offline clones, ElevenLabs, or Fish zero-shot).
        for entry in ClonedVoices.entries() where entry.isPlayable {
            appendUnique(CastVoiceSlot(id: entry.id, gender: entry.card.gender, age: entry.card.age))
        }

        // 5. Ensure curated Edge troupe slots exist for Edge Free or when pool is thin.
        if preset == "edge_free" || out.isEmpty {
            let edgeDefaults = isEnglish ? defaultEdgeEnSlots : defaultEdgeZhSlots
            for slot in edgeDefaults {
                appendUnique(slot)
            }
        }

        let _ = core
        return out
    }

    private nonisolated static func directorRank(_ p: CloudVoice.Provider) -> Int {
        switch p {
        case .xiaomi: 0
        case .moss: 1
        case .gemini: 2
        case .minimax: 3
        case .fish: 4
        case .volcengine: 5
        case .dashscope: 6
        case .elevenlabs: 7
        case .openai: 8
        case .azure: 9
        case .voicestudio, .voicebox, .mlxaudio, .speaches, .local: 10
        case .siliconflow, .deepgram: 11
        case .edge, .free: 12
        }
    }

    private nonisolated static func parseGenderTag(_ raw: String?) -> CharacterGender {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "m", "male": .m
        case "f", "female": .f
        default: .unknown
        }
    }

    private nonisolated static func parseAgeTag(_ raw: String?) -> CharacterAge {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "child": .child
        case "teen": .teen
        case "young": .young
        case "middle", "middle_aged": .middle
        case "old", "elder", "elderly": .old
        default: .young
        }
    }

    // MARK: - Multi-Voice Sentence Rendering + 3-Sentence Lookahead Prefetch

    /// Resolves `CastConfig` and renders one sentence with native multi-voice + full `VoiceActing`
    /// pass-through + 1ms Rust DSP loudness & inner-thought EQ polish.
    /// Returns `nil` when multi-voice is OFF so `Player` falls through to regular single-voice reading.
    @concurrent nonisolated static func renderSentence(
        core: YuyueCore,
        dataDir: URL,
        bookID: String,
        section: UInt32,
        sentence: Int,
        language: String,
        defaultNarratorID: String
    ) async throws -> (speech: Speech?, roleName: String?)? {
        guard let cfg = try? core.castConfig(bookId: bookID), cfg.enabled, cfg.mode != .off else {
            return nil
        }
        if cfg.mode == .troupe {
            await MainActor.run {
                CastScriptWorker.shared.ensureAttributed(core: core, bookID: bookID, section: section, prefetchNext: true)
            }
        }
        let slots = await voiceSlots(core: core, dataDir: dataDir, language: language, bookID: bookID, preset: cfg.troupePreset)
        let plan = try core.castSectionPlan(
            bookId: bookID,
            section: section,
            voices: slots,
            defaultNarratorVoice: defaultNarratorID
        )
        let segs = plan.filter { Int($0.sentence) == sentence }
        if segs.isEmpty {
            // Sentence had only a skipped speech tag (轻剧化) or whitespace.
            return (nil, nil)
        }

        var stitchedSamples: [Float] = []
        var primaryRole: String?
        for seg in segs {
            try Task.checkCancellation()
            if primaryRole == nil, let role = seg.roleName, !role.isEmpty {
                primaryRole = role
            }
            let voice = await MainActor.run {
                Voices.find(seg.voiceId, bookID: bookID) ?? Voices.find(defaultNarratorID, bookID: bookID)
            }
            guard let voice else { continue }
            let acting = actingFor(seg)
            guard let baseSpeech = try await voice.render(seg.text, language: language, acting: acting) else { continue }
            let baseSamples = extractMono48k(baseSpeech)
            guard !baseSamples.isEmpty else { continue }
            let polished = core.castPolishPcm(
                samples: baseSamples,
                rate: 48_000,
                pauseAfterMs: seg.pauseAfterMs,
                utteranceKind: seg.utteranceKind
            )
            stitchedSamples.append(contentsOf: polished.samples)
        }

        guard !stitchedSamples.isEmpty else { return (nil, primaryRole) }
        return (makeSpeech48k(stitchedSamples), primaryRole)
    }

    /// Triggers 3-sentence background prefetch ahead of `sentence` during multi-voice playback,
    /// warming each voice's persistent disk cache with the exact acting cues.
    func prefetchAhead(
        core: YuyueCore,
        dataDir: URL,
        bookID: String,
        section: UInt32,
        fromSentence: Int,
        language: String,
        defaultNarratorID: String
    ) {
        prefetchTasks[bookID]?.cancel()
        prefetchTasks[bookID] = Task.detached(priority: .utility) {
            guard let cfg = try? core.castConfig(bookId: bookID), cfg.enabled, cfg.mode != .off else { return }
            let slots = await Self.voiceSlots(core: core, dataDir: dataDir, language: language, bookID: bookID, preset: cfg.troupePreset)
            guard let plan = try? core.castSectionPlan(
                bookId: bookID,
                section: section,
                voices: slots,
                defaultNarratorVoice: defaultNarratorID
            ) else { return }
            let targetSentences = Set((fromSentence + 1) ... (fromSentence + 3))
            let upcoming = plan.filter { targetSentences.contains(Int($0.sentence)) }
            for seg in upcoming {
                if Task.isCancelled { return }
                let voice = await MainActor.run { Voices.find(seg.voiceId, bookID: bookID) }
                guard let voice else { continue }
                let acting = Self.actingFor(seg)
                _ = try? await voice.render(seg.text, language: language, acting: acting)
            }
        }
    }

    nonisolated static func actingFor(_ seg: CastPlaySegment) -> VoiceActing? {
        let va = VoiceActing(
            direction: seg.direction,
            mood: seg.mood,
            utteranceKind: seg.utteranceKind,
            voicePersona: seg.voicePersona,
            prevContext: seg.prevContext
        )
        return va.isFlat ? nil : va
    }

    nonisolated static func extractMono48k(_ speech: Speech) -> [Float] {
        let count = Int(speech.buffer.frameLength)
        guard count > 0, let ptr = speech.buffer.floatChannelData?.pointee else { return [] }
        return Array(UnsafeBufferPointer(start: ptr, count: count))
    }

    nonisolated static func makeSpeech48k(_ samples: [Float]) -> Speech? {
        guard !samples.isEmpty,
              let buf = AVAudioPCMBuffer(pcmFormat: Speech.format, frameCapacity: AVAudioFrameCount(samples.count)),
              let dst = buf.floatChannelData?.pointee else { return nil }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            if let base = src.baseAddress {
                dst.update(from: base, count: samples.count)
            }
        }
        return Speech(buffer: buf)
    }
}

/// Serializes incremental SSE line flushes during 1-Pass attribution so characters and bubbles
/// stream into the UI within ~1–2s without partial-line corruption or concurrent SQLite writes.
private actor CastStreamFlusher {
    private let core: YuyueCore
    private let bookID: String
    private let section: UInt32
    private let chunkIndex: UInt32
    private let onApplied: @Sendable (CastApplyResult) -> Void

    private var pendingPrefix: String?
    private var lastFlushedBytes = 0
    private var lastFlushTime: ContinuousClock.Instant = .now - .seconds(1)
    private var draining = false

    init(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        chunkIndex: UInt32,
        onApplied: @escaping @Sendable (CastApplyResult) -> Void
    ) {
        self.core = core
        self.bookID = bookID
        self.section = section
        self.chunkIndex = chunkIndex
        self.onApplied = onApplied
    }

    func offer(_ cumulative: String) {
        guard let nl = cumulative.lastIndex(of: "\n") else { return }
        let prefix = String(cumulative[...nl])
        let byteCount = prefix.utf8.count
        guard byteCount > lastFlushedBytes else { return }
        pendingPrefix = prefix
        if !draining {
            draining = true
            Task { await self.drainLoop() }
        }
    }

    private func drainLoop() async {
        while let next = pendingPrefix {
            pendingPrefix = nil
            if lastFlushedBytes > 0 {
                let elapsed = ContinuousClock.now - lastFlushTime
                if elapsed < .milliseconds(320) {
                    try? await Task.sleep(for: .milliseconds(320) - elapsed)
                    if let newer = pendingPrefix {
                        pendingPrefix = nil
                        apply(newer)
                        continue
                    }
                }
            }
            apply(next)
        }
        draining = false
    }

    private func apply(_ prefix: String) {
        lastFlushedBytes = prefix.utf8.count
        lastFlushTime = .now
        if let res = try? core.castApplyChunkLines(
            bookId: bookID,
            section: section,
            chunkIndex: chunkIndex,
            text: prefix,
            isFinal: false
        ) {
            onApplied(res)
        }
    }

    func drain() async {
        pendingPrefix = nil
        while draining {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }
}
