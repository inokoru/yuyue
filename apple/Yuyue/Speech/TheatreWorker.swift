@preconcurrency import AVFoundation
import Foundation
import MediaPlayer
import YuyueCore

/// Audio-Drama ("声剧") production worker, playback coordinator, and M4B exporter (shared across macOS & iOS).
///
/// - Calls Book Companion LLM with Core's 6-rule Sound Director prompt (`theatre_script_prompt`)
/// - Compiles each scene for the selected engine (`Gemini38Multi` / `ElevenDialogue` / `FishDrama3`
///   / `SeedAudio15` / `QwenAudioNext`) with automatic, transparent fallback to `L2Sequential`
///   using any configured Yuyue voice + full `VoiceActing` + Rust `-18 LUFS` / `InnerOs` mix
/// - Persists scene WAVs locally under `<dataDir>/books/<bookID>/theatre/sec_<n>/scene_<i>.wav`
/// - Supports single-scene Retake, live `activeSourceSentence` tracking for "跳回原文", and `.m4b` export.
@MainActor @Observable final class TheatreWorker {
    static let shared = TheatreWorker()

    static let updated = Notification.Name("yuyue.theatreUpdated")

    enum JobState: Equatable {
        case idle
        case scripting(part: Int, totalParts: Int)
        case rendering(done: Int, total: Int, sceneTitle: String)
        case retaking(sceneIndex: UInt32)
        case failed(String)
    }

    struct BatchProgress: Equatable {
        let doneChapters: Int
        let totalChapters: Int
        let activeSection: UInt32
    }

    private enum L3RenderOutcome {
        case rendered(wav: Data, durationMs: UInt32, timings: [TheatreEventTiming], engine: TheatreEngine)
        case fallback(reason: String?)
    }

    private(set) var jobStates: [String: JobState] = [:]
    private(set) var fallbackNotices: [String: String] = [:]
    private(set) var batchByBook: [String: BatchProgress] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var batchTasks: [String: Task<Void, Never>] = [:]

    // Active playback state
    private(set) var playingBookID: String?
    private(set) var playingBookTitle: String = ""
    private(set) var playingSection: UInt32?
    private(set) var playingSceneIndex: UInt32?
    private(set) var isPlaying = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var playbackRate: Float = 1.0
    private(set) var activeEventIndex: UInt32?
    private(set) var activeSourceSentence: Int?
    private(set) var activeSubtitle: String = ""

    static let supportedRates: [Float] = [0.8, 1.0, 1.25, 1.5, 2.0]
    static let seedAudioKeyName = "theatre.seedAudio.falKey"

    private var audioPlayer: AVAudioPlayer?
    private var tickTask: Task<Void, Never>?
    private var playbackEpisode: TheatreEpisode?
    private var playbackDataDir: URL?
    private var remoteTokens: [Any] = []
    private var ownsRemote = false

    static var seedAudioKey: String? {
        Keychain.read(seedAudioKeyName).flatMap {
            let t = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
    }

    static func setSeedAudioKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            Keychain.delete(seedAudioKeyName)
        } else {
            Keychain.write(seedAudioKeyName, trimmed)
        }
        NotificationCenter.default.post(name: updated, object: nil)
    }

    static var geminiTheatreKey: String? {
        CloudVoice.Provider.gemini.key ?? CloudVoice.Provider.gemini.companionSharedKey
    }

    #if DEBUG
    static var isDemoMode: Bool {
        UserDefaults.standard.bool(forKey: "debugCastTheatreDemo")
    }
    #endif

    static func isEngineConfigured(_ engine: TheatreEngine) -> Bool {
        #if DEBUG
        if isDemoMode { return engine != .qwenAudioNext }
        #endif
        return switch engine {
        case .seedAudio15: seedAudioKey != nil
        case .gemini38Multi: geminiTheatreKey != nil
        case .elevenDialogue: CloudVoice.Provider.elevenlabs.isSetUp
        case .fishDrama3: CloudVoice.Provider.fish.isSetUp
        case .l2Sequential: true
        case .qwenAudioNext: false
        }
    }

    private init() {
        NotificationCenter.default.addObserver(forName: .yyAudioClaimed, object: nil, queue: .main) { [weak self] note in
            let isOther = (note.object as AnyObject?) !== self
            MainActor.assumeIsolated {
                guard let self, isOther else { return }
                self.pauseIfPlaying()
            }
        }
    }

    static func episodeKey(bookID: String, section: UInt32) -> String {
        "\(bookID)::\(section)"
    }

    func jobState(bookID: String, section: UInt32) -> JobState {
        jobStates[Self.episodeKey(bookID: bookID, section: section)] ?? .idle
    }

    func isBusy(bookID: String, section: UInt32) -> Bool {
        if batchByBook[bookID] != nil { return true }
        switch jobState(bookID: bookID, section: section) {
        case .scripting, .rendering, .retaking: return true
        case .idle, .failed: return false
        }
    }

    /// Short live status for background indicators (e.g. reader listen card / `⋯` menu row).
    func backgroundStatusText(bookID: String, section: UInt32) -> String? {
        if let batch = batchByBook[bookID] {
            return String(localized: "声剧 \(batch.doneChapters + 1)/\(batch.totalChapters) 章")
        }
        switch jobState(bookID: bookID, section: section) {
        case .scripting(let part, let total):
            if total > 1 {
                return String(localized: "声剧分镜 \(part)/\(total)")
            }
            return String(localized: "声剧分镜中")
        case .rendering(let done, let total, _):
            return String(localized: "声剧 \(done + 1)/\(total) 段")
        case .retaking(let idx):
            return String(localized: "重做第 \(idx + 1) 段")
        case .idle, .failed:
            return nil
        }
    }

    func fallbackNotice(bookID: String, section: UInt32) -> String? {
        fallbackNotices[Self.episodeKey(bookID: bookID, section: section)]
    }

    func clearFallbackNotice(bookID: String, section: UInt32) {
        fallbackNotices.removeValue(forKey: Self.episodeKey(bookID: bookID, section: section))
    }

    func pauseIfPlaying() {
        guard isPlaying else { return }
        tickTask?.cancel()
        tickTask = nil
        audioPlayer?.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func cyclePlaybackRate() {
        let idx = Self.supportedRates.firstIndex(where: { abs($0 - playbackRate) < 0.01 }) ?? 1
        setPlaybackRate(Self.supportedRates[(idx + 1) % Self.supportedRates.count])
    }

    func setPlaybackRate(_ rate: Float) {
        playbackRate = max(0.5, min(3.0, rate))
        if let p = audioPlayer {
            p.enableRate = true
            p.rate = playbackRate
        }
        updateNowPlaying()
    }

    func isPlayingEpisode(bookID: String, section: UInt32) -> Bool {
        playingBookID == bookID && playingSection == section && isPlaying
    }

    /// Selects the highest-capability configured backend automatically (Seed Audio 1.5 -> Gemini -> ElevenLabs -> Fish Drama 3 -> L2).
    static func recommendedEngine() -> TheatreEngine {
        #if DEBUG
        if isDemoMode { return .seedAudio15 }
        #endif
        if seedAudioKey != nil { return .seedAudio15 }
        if geminiTheatreKey != nil { return .gemini38Multi }
        if CloudVoice.Provider.elevenlabs.isSetUp { return .elevenDialogue }
        if CloudVoice.Provider.fish.isSetUp { return .fishDrama3 }
        return .l2Sequential
    }

    static func sceneAudioURL(dataDir: URL, bookID: String, section: UInt32, relPath: String) -> URL {
        dataDir
            .appending(path: "books")
            .appending(path: bookID)
            .appending(path: "theatre")
            .appending(path: "sec_\(section)")
            .appending(path: relPath)
    }

    // MARK: - Episode Generation

    func generateChapter(
        core: YuyueCore,
        dataDir: URL,
        bookID: String,
        section: UInt32,
        language: String,
        defaultNarratorID: String,
        preferredEngine: TheatreEngine?,
        directorNote: String?
    ) {
        let key = Self.episodeKey(bookID: bookID, section: section)
        #if DEBUG
        if Self.isDemoMode {
            let engine = preferredEngine ?? Self.recommendedEngine()
            batchTasks[bookID]?.cancel()
            batchTasks[bookID] = nil
            batchByBook[bookID] = nil
            tasks[key]?.cancel()
            fallbackNotices.removeValue(forKey: key)
            jobStates[key] = .scripting(part: 1, totalParts: 1)
            NotificationCenter.default.post(name: Self.updated, object: key)
            tasks[key] = Task { [weak self] in
                guard let self else { return }
                defer {
                    self.tasks[key] = nil
                    NotificationCenter.default.post(name: Self.updated, object: key)
                }
                await self.runDemoChapterPipeline(
                    core: core, dataDir: dataDir, bookID: bookID,
                    section: section, engine: engine, directorNote: directorNote
                )
            }
            return
        }
        #endif
        guard let llm = CastScriptWorker.llmConfig else {
            jobStates[key] = .failed(String(localized: "尚未配置大模型，请在「设置 · 书伴」中添加服务商"))
            return
        }

        let engine = preferredEngine ?? Self.recommendedEngine()
        batchTasks[bookID]?.cancel()
        batchTasks[bookID] = nil
        batchByBook[bookID] = nil
        tasks[key]?.cancel()
        fallbackNotices.removeValue(forKey: key)
        jobStates[key] = .scripting(part: 1, totalParts: 1)
        NotificationCenter.default.post(name: Self.updated, object: key)

        tasks[key] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.tasks[key] = nil
                NotificationCenter.default.post(name: Self.updated, object: key)
            }
            await self.runChapterPipeline(
                core: core,
                dataDir: dataDir,
                bookID: bookID,
                section: section,
                engine: engine,
                llm: llm,
                language: language,
                defaultNarratorID: defaultNarratorID,
                directorNote: directorNote
            )
        }
    }

    /// Generates the current chapter and optionally queues up to 3 subsequent chapters in sequence.
    func generateChapters(
        core: YuyueCore,
        dataDir: URL,
        bookID: String,
        sections: [UInt32],
        language: String,
        defaultNarratorID: String,
        preferredEngine: TheatreEngine?,
        directorNote: String?
    ) {
        let unique = sections.reduce(into: [UInt32]()) { acc, sec in
            if !acc.contains(sec) { acc.append(sec) }
        }
        guard let first = unique.first else { return }
        if unique.count == 1 {
            generateChapter(
                core: core,
                dataDir: dataDir,
                bookID: bookID,
                section: first,
                language: language,
                defaultNarratorID: defaultNarratorID,
                preferredEngine: preferredEngine,
                directorNote: directorNote
            )
            return
        }

        #if DEBUG
        if Self.isDemoMode {
            let engine = preferredEngine ?? Self.recommendedEngine()
            batchTasks[bookID]?.cancel()
            for sec in unique {
                tasks[Self.episodeKey(bookID: bookID, section: sec)]?.cancel()
                tasks[Self.episodeKey(bookID: bookID, section: sec)] = nil
            }
            batchByBook[bookID] = BatchProgress(doneChapters: 0, totalChapters: unique.count, activeSection: first)
            NotificationCenter.default.post(name: Self.updated, object: bookID)
            batchTasks[bookID] = Task { [weak self] in
                guard let self else { return }
                defer {
                    self.batchTasks[bookID] = nil
                    self.batchByBook[bookID] = nil
                    NotificationCenter.default.post(name: Self.updated, object: bookID)
                }
                for (idx, sec) in unique.enumerated() {
                    if Task.isCancelled { break }
                    self.batchByBook[bookID] = BatchProgress(doneChapters: idx, totalChapters: unique.count, activeSection: sec)
                    let key = Self.episodeKey(bookID: bookID, section: sec)
                    self.fallbackNotices.removeValue(forKey: key)
                    self.jobStates[key] = .scripting(part: 1, totalParts: 1)
                    NotificationCenter.default.post(name: Self.updated, object: key)
                    let ok = await self.runDemoChapterPipeline(
                        core: core, dataDir: dataDir, bookID: bookID,
                        section: sec, engine: engine, directorNote: directorNote
                    )
                    if !ok { break }
                }
            }
            return
        }
        #endif

        guard let llm = CastScriptWorker.llmConfig else {
            jobStates[Self.episodeKey(bookID: bookID, section: first)] = .failed(String(localized: "尚未配置大模型，请在「设置 · 书伴」中添加服务商"))
            return
        }

        let engine = preferredEngine ?? Self.recommendedEngine()
        batchTasks[bookID]?.cancel()
        for sec in unique {
            tasks[Self.episodeKey(bookID: bookID, section: sec)]?.cancel()
            tasks[Self.episodeKey(bookID: bookID, section: sec)] = nil
        }

        batchByBook[bookID] = BatchProgress(doneChapters: 0, totalChapters: unique.count, activeSection: first)
        NotificationCenter.default.post(name: Self.updated, object: bookID)

        batchTasks[bookID] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.batchTasks[bookID] = nil
                self.batchByBook[bookID] = nil
                NotificationCenter.default.post(name: Self.updated, object: bookID)
            }
            for (idx, sec) in unique.enumerated() {
                if Task.isCancelled { break }
                self.batchByBook[bookID] = BatchProgress(doneChapters: idx, totalChapters: unique.count, activeSection: sec)
                let key = Self.episodeKey(bookID: bookID, section: sec)
                self.fallbackNotices.removeValue(forKey: key)
                self.jobStates[key] = .scripting(part: 1, totalParts: 1)
                NotificationCenter.default.post(name: Self.updated, object: key)

                let ok = await self.runChapterPipeline(
                    core: core,
                    dataDir: dataDir,
                    bookID: bookID,
                    section: sec,
                    engine: engine,
                    llm: llm,
                    language: language,
                    defaultNarratorID: defaultNarratorID,
                    directorNote: directorNote
                )
                if !ok { break }
            }
        }
    }

    /// Renders only scenes that do not yet have local audio (e.g. imported `.yyscript` storyboards,
    /// interrupted runs, or scenes edited in-place) without re-calling the Sound Director LLM.
    func renderMissingScenes(
        core: YuyueCore,
        dataDir: URL,
        bookID: String,
        section: UInt32,
        language: String,
        defaultNarratorID: String,
        preferredEngine: TheatreEngine?
    ) {
        let key = Self.episodeKey(bookID: bookID, section: section)
        guard let existing = try? core.theatreEpisode(bookId: bookID, section: section), !existing.scenes.isEmpty else {
            return
        }
        let engine = preferredEngine ?? existing.engine
        tasks[key]?.cancel()
        fallbackNotices.removeValue(forKey: key)
        jobStates[key] = .rendering(done: 0, total: max(1, existing.scenes.count), sceneTitle: existing.scenes.first?.title ?? "")
        NotificationCenter.default.post(name: Self.updated, object: key)

        tasks[key] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.tasks[key] = nil
                NotificationCenter.default.post(name: Self.updated, object: key)
            }
            do {
                let slots = Self.slotsForTheatre(core: core, dataDir: dataDir, language: language, bookID: bookID, engine: engine)
                var episode = try await Self.resolveVoices(
                    core: core,
                    bookID: bookID,
                    section: section,
                    slots: slots,
                    defaultNarratorID: defaultNarratorID
                )
                let total = max(1, episode.scenes.count)
                for scene in episode.scenes {
                    try Task.checkCancellation()
                    if let rel = scene.audioRelPath, !rel.isEmpty {
                        let url = Self.sceneAudioURL(dataDir: dataDir, bookID: bookID, section: section, relPath: rel)
                        if FileManager.default.fileExists(atPath: url.path) { continue }
                    }
                    self.jobStates[key] = .rendering(done: Int(scene.sceneIndex), total: total, sceneTitle: scene.title)
                    NotificationCenter.default.post(name: Self.updated, object: key)
                    episode = try await self.renderAndStoreScene(
                        core: core,
                        dataDir: dataDir,
                        bookID: bookID,
                        section: section,
                        sceneIndex: scene.sceneIndex,
                        engine: engine,
                        language: language,
                        defaultNarratorID: defaultNarratorID
                    )
                }
                self.jobStates[key] = .idle
                if self.playingBookID == bookID && self.playingSection == section {
                    self.playbackEpisode = episode
                }
            } catch is CancellationError {
                self.jobStates[key] = .idle
            } catch {
                self.jobStates[key] = .failed(Companion.message(for: error))
            }
        }
    }

    /// Re-renders audio for a single scene without re-running the Sound Director LLM.
    func rerenderScene(
        core: YuyueCore,
        dataDir: URL,
        bookID: String,
        section: UInt32,
        sceneIndex: UInt32,
        language: String,
        defaultNarratorID: String,
        preferredEngine: TheatreEngine?
    ) {
        let key = Self.episodeKey(bookID: bookID, section: section)
        guard let existing = try? core.theatreEpisode(bookId: bookID, section: section),
              let scene = existing.scenes.first(where: { $0.sceneIndex == sceneIndex }) else {
            return
        }
        let engine = preferredEngine ?? existing.engine
        tasks[key]?.cancel()
        fallbackNotices.removeValue(forKey: key)
        jobStates[key] = .rendering(done: Int(sceneIndex), total: max(1, existing.scenes.count), sceneTitle: scene.title)
        NotificationCenter.default.post(name: Self.updated, object: key)

        tasks[key] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.tasks[key] = nil
                NotificationCenter.default.post(name: Self.updated, object: key)
            }
            do {
                let slots = Self.slotsForTheatre(core: core, dataDir: dataDir, language: language, bookID: bookID, engine: engine)
                _ = try await Self.resolveVoices(
                    core: core,
                    bookID: bookID,
                    section: section,
                    slots: slots,
                    defaultNarratorID: defaultNarratorID
                )
                let finished = try await self.renderAndStoreScene(
                    core: core,
                    dataDir: dataDir,
                    bookID: bookID,
                    section: section,
                    sceneIndex: sceneIndex,
                    engine: engine,
                    language: language,
                    defaultNarratorID: defaultNarratorID
                )
                self.jobStates[key] = .idle
                if self.playingBookID == bookID && self.playingSection == section {
                    self.playbackEpisode = finished
                }
            } catch is CancellationError {
                self.jobStates[key] = .idle
            } catch {
                self.jobStates[key] = .failed(Companion.message(for: error))
            }
        }
    }

    func updateSceneSpeaker(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        sceneIndex: UInt32,
        speakerID: String,
        voiceID: String?
    ) {
        if playingBookID == bookID && playingSection == section && playingSceneIndex == sceneIndex {
            stop()
        }
        let cardID = voiceID.flatMap { ($0.hasPrefix("cloned.") || $0.hasPrefix("card.")) ? $0 : nil }
        _ = try? core.theatreUpdateSceneSpeaker(
            bookId: bookID,
            section: section,
            sceneIndex: sceneIndex,
            speakerId: speakerID,
            voiceId: voiceID,
            voiceCardId: cardID
        )
        NotificationCenter.default.post(name: Self.updated, object: Self.episodeKey(bookID: bookID, section: section))
    }

    func updateSceneCues(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        sceneIndex: UInt32,
        acousticSpace: String,
        ambienceCue: String,
        bgmCue: String?
    ) {
        if playingBookID == bookID && playingSection == section && playingSceneIndex == sceneIndex {
            stop()
        }
        _ = try? core.theatreUpdateSceneCues(
            bookId: bookID,
            section: section,
            sceneIndex: sceneIndex,
            acousticSpace: acousticSpace,
            ambienceCue: ambienceCue,
            bgmCue: bgmCue
        )
        NotificationCenter.default.post(name: Self.updated, object: Self.episodeKey(bookID: bookID, section: section))
    }

    @discardableResult
    private func runChapterPipeline(
        core: YuyueCore,
        dataDir: URL,
        bookID: String,
        section: UInt32,
        engine: TheatreEngine,
        llm: CompanionConfig,
        language: String,
        defaultNarratorID: String,
        directorNote: String?
    ) async -> Bool {
        let key = Self.episodeKey(bookID: bookID, section: section)
        do {
            let slots = Self.slotsForTheatre(
                core: core,
                dataDir: dataDir,
                language: language,
                bookID: bookID,
                engine: engine
            )
            var episode: TheatreEpisode?
            var partIndex: UInt32 = 0
            while true {
                try Task.checkCancellation()
                guard let prompt = try await Self.makeScriptPartPrompt(
                    core: core,
                    bookID: bookID,
                    section: section,
                    partIndex: partIndex,
                    engine: engine,
                    directorNote: directorNote
                ) else {
                    break
                }
                self.jobStates[key] = .scripting(
                    part: Int(prompt.partIndex) + 1,
                    totalParts: max(1, Int(prompt.totalParts))
                )
                NotificationCenter.default.post(name: Self.updated, object: key)

                let reply = try await Companion.answer(
                    llm,
                    system: prompt.systemPrompt,
                    prompt: prompt.userPrompt,
                    maxTokens: Int(prompt.maxOutputTokens),
                    fast: false,
                    source: .drama
                )
                try Task.checkCancellation()

                episode = try await Self.applyScriptPart(
                    core: core,
                    bookID: bookID,
                    section: section,
                    partIndex: partIndex,
                    engine: engine,
                    llmOutput: reply,
                    slots: slots,
                    defaultNarratorID: defaultNarratorID
                )
                NotificationCenter.default.post(name: Self.updated, object: key)

                partIndex += 1
                if partIndex >= prompt.totalParts { break }
            }

            guard var activeEpisode = episode, !activeEpisode.scenes.isEmpty else {
                throw NSError(domain: "YuyueTheatre", code: 6, userInfo: [NSLocalizedDescriptionKey: String(localized: "本章暂无可编排的正文内容")])
            }

            let total = max(1, activeEpisode.scenes.count)
            for scene in activeEpisode.scenes {
                try Task.checkCancellation()
                self.jobStates[key] = .rendering(
                    done: Int(scene.sceneIndex),
                    total: total,
                    sceneTitle: scene.title
                )
                NotificationCenter.default.post(name: Self.updated, object: key)

                activeEpisode = try await self.renderAndStoreScene(
                    core: core,
                    dataDir: dataDir,
                    bookID: bookID,
                    section: section,
                    sceneIndex: scene.sceneIndex,
                    engine: engine,
                    language: language,
                    defaultNarratorID: defaultNarratorID
                )
            }

            self.jobStates[key] = .idle
            if self.playingBookID == bookID && self.playingSection == section {
                self.playbackEpisode = activeEpisode
            }
            return true
        } catch is CancellationError {
            self.jobStates[key] = .idle
            return false
        } catch {
            let msg = Companion.message(for: error)
            self.jobStates[key] = .failed(msg)
            if var ep = try? core.theatreEpisode(bookId: bookID, section: section) {
                ep.status = .failed
                ep.errorMessage = msg
                try? core.theatreSaveEpisode(bookId: bookID, episode: ep)
            }
            return false
        }
    }

    /// Prioritizes voice slots matching the target Theatre engine so native L3 APIs (ElevenLabs,
    /// Fish Drama 3, Gemini, Seed Audio 1.5) receive compatible voices & reference VoiceCards.
    private static func slotsForTheatre(
        core: YuyueCore,
        dataDir: URL,
        language: String,
        bookID: String,
        engine: TheatreEngine
    ) -> [CastVoiceSlot] {
        let base = CastScriptWorker.voiceSlots(
            core: core,
            dataDir: dataDir,
            language: language,
            bookID: bookID,
            preset: "cloud_director"
        )
        let prefix: String? = switch engine {
        case .elevenDialogue: "cloud.elevenlabs."
        case .fishDrama3: "cloud.fish."
        case .gemini38Multi: "cloud.gemini."
        case .seedAudio15: nil
        case .qwenAudioNext, .l2Sequential: nil
        }
        if engine == .seedAudio15 {
            let cards = base.filter { $0.id.hasPrefix("cloned.") || $0.id.hasPrefix("card.") }
            let rest = base.filter { !($0.id.hasPrefix("cloned.") || $0.id.hasPrefix("card.")) }
            return cards + rest
        }
        guard let prefix else { return base }
        let preferred = base.filter { $0.id.hasPrefix(prefix) }
        let rest = base.filter { !$0.id.hasPrefix(prefix) }
        return preferred + rest
    }

    // MARK: - Single-Scene Retake

    func retakeScene(
        core: YuyueCore,
        dataDir: URL,
        bookID: String,
        section: UInt32,
        sceneIndex: UInt32,
        language: String,
        defaultNarratorID: String,
        userNote: String
    ) {
        let key = Self.episodeKey(bookID: bookID, section: section)
        #if DEBUG
        if Self.isDemoMode {
            tasks[key]?.cancel()
            fallbackNotices.removeValue(forKey: key)
            jobStates[key] = .retaking(sceneIndex: sceneIndex)
            NotificationCenter.default.post(name: Self.updated, object: key)
            tasks[key] = Task { [weak self] in
                guard let self else { return }
                defer {
                    self.tasks[key] = nil
                    NotificationCenter.default.post(name: Self.updated, object: key)
                }
                await self.runDemoRetake(
                    core: core, dataDir: dataDir, bookID: bookID,
                    section: section, sceneIndex: sceneIndex, userNote: userNote
                )
            }
            return
        }
        #endif
        guard let llm = CastScriptWorker.llmConfig else {
            jobStates[key] = .failed(String(localized: "尚未配置大模型，请在「设置 · 书伴」中添加服务商"))
            return
        }

        tasks[key]?.cancel()
        fallbackNotices.removeValue(forKey: key)
        jobStates[key] = .retaking(sceneIndex: sceneIndex)
        NotificationCenter.default.post(name: Self.updated, object: key)

        tasks[key] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.tasks[key] = nil
                NotificationCenter.default.post(name: Self.updated, object: key)
            }
            do {
                let prompt = try await Self.makeRetakePrompt(
                    core: core,
                    bookID: bookID,
                    section: section,
                    sceneIndex: sceneIndex,
                    userNote: userNote
                )
                try Task.checkCancellation()

                let reply = try await Companion.answer(
                    llm,
                    system: prompt.systemPrompt,
                    prompt: prompt.userPrompt,
                    maxTokens: Int(prompt.maxOutputTokens),
                    fast: false,
                    source: .drama
                )
                try Task.checkCancellation()

                let currentEngine = (try? core.theatreEpisode(bookId: bookID, section: section))?.engine ?? Self.recommendedEngine()
                let slots = Self.slotsForTheatre(
                    core: core,
                    dataDir: dataDir,
                    language: language,
                    bookID: bookID,
                    engine: currentEngine
                )
                let updatedEp = try await Self.applyRetake(
                    core: core,
                    bookID: bookID,
                    section: section,
                    sceneIndex: sceneIndex,
                    llmOutput: reply,
                    slots: slots,
                    defaultNarratorID: defaultNarratorID
                )
                let finished = try await self.renderAndStoreScene(
                    core: core,
                    dataDir: dataDir,
                    bookID: bookID,
                    section: section,
                    sceneIndex: sceneIndex,
                    engine: updatedEp.engine,
                    language: language,
                    defaultNarratorID: defaultNarratorID
                )
                self.jobStates[key] = .idle
                if self.playingBookID == bookID && self.playingSection == section {
                    self.playbackEpisode = finished
                }
            } catch is CancellationError {
                self.jobStates[key] = .idle
            } catch {
                self.jobStates[key] = .failed(Companion.message(for: error))
            }
        }
    }

    func cancel(bookID: String, section: UInt32) {
        let key = Self.episodeKey(bookID: bookID, section: section)
        tasks[key]?.cancel()
        tasks[key] = nil
        if let batch = batchByBook[bookID] {
            batchTasks[bookID]?.cancel()
            batchTasks[bookID] = nil
            batchByBook[bookID] = nil
            jobStates[Self.episodeKey(bookID: bookID, section: batch.activeSection)] = .idle
        }
        jobStates[key] = .idle
        NotificationCenter.default.post(name: Self.updated, object: key)
    }

    func deleteEpisode(core: YuyueCore, bookID: String, section: UInt32) {
        cancel(bookID: bookID, section: section)
        if playingBookID == bookID && playingSection == section {
            stop()
        }
        try? core.theatreDeleteEpisode(bookId: bookID, section: section)
        NotificationCenter.default.post(name: Self.updated, object: Self.episodeKey(bookID: bookID, section: section))
    }

    func swapSceneTake(core: YuyueCore, dataDir: URL, bookID: String, section: UInt32, sceneIndex: UInt32) -> TheatreEpisode? {
        guard let updated = try? core.theatreSwapSceneTake(bookId: bookID, section: section, sceneIndex: sceneIndex) else {
            return nil
        }
        if playingBookID == bookID && playingSection == section {
            playbackEpisode = updated
            if playingSceneIndex == sceneIndex, isPlaying {
                play(episode: updated, dataDir: dataDir, sceneIndex: sceneIndex)
            }
        }
        NotificationCenter.default.post(name: Self.updated, object: Self.episodeKey(bookID: bookID, section: section))
        return updated
    }

    func keepSceneTake(core: YuyueCore, bookID: String, section: UInt32, sceneIndex: UInt32) -> TheatreEpisode? {
        guard let updated = try? core.theatreKeepSceneTake(bookId: bookID, section: section, sceneIndex: sceneIndex) else {
            return nil
        }
        if playingBookID == bookID && playingSection == section {
            playbackEpisode = updated
        }
        NotificationCenter.default.post(name: Self.updated, object: Self.episodeKey(bookID: bookID, section: section))
        return updated
    }

    // MARK: - Scene Rendering (L3 native with automatic L2Sequential fallback)

    private func renderAndStoreScene(
        core: YuyueCore,
        dataDir: URL,
        bookID: String,
        section: UInt32,
        sceneIndex: UInt32,
        engine: TheatreEngine,
        language: String,
        defaultNarratorID: String
    ) async throws -> TheatreEpisode {
        let compiled = try await Self.compileScene(
            core: core,
            bookID: bookID,
            section: section,
            sceneIndex: sceneIndex,
            engine: engine
        )

        let dir = dataDir
            .appending(path: "books")
            .appending(path: bookID)
            .appending(path: "theatre")
            .appending(path: "sec_\(section)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let prevRel = (try? core.theatreEpisode(bookId: bookID, section: section))?
            .scenes.first(where: { $0.sceneIndex == sceneIndex })?.prevAudioRelPath
        let relPath = prevRel == "scene_\(sceneIndex).wav" ? "scene_\(sceneIndex)_v2.wav" : "scene_\(sceneIndex).wav"
        let outURL = dir.appending(path: relPath)

        // Channel 1: Native L3 single-pass render when configured & supported.
        let l3Outcome = await tryNativeL3Render(core: core, bookID: bookID, compiled: compiled)
        switch l3Outcome {
        case .rendered(let wavData, let durationMs, let timings, let usedEngine):
            try wavData.write(to: outURL, options: .atomic)
            return try await Self.recordSceneAudio(
                core: core,
                bookID: bookID,
                section: section,
                sceneIndex: sceneIndex,
                audioRelPath: relPath,
                durationMs: durationMs,
                timings: timings,
                engineUsed: usedEngine
            )
        case .fallback(let reason):
            if let reason, !reason.isEmpty {
                fallbackNotices[Self.episodeKey(bookID: bookID, section: section)] = reason
            }
        }

        // Channel 2: Universal L2Sequential fallback + Rust -18 LUFS / InnerOs / overlap mixer.
        var clips: [TheatreMixClip] = []
        for line in compiled.lines {
            try Task.checkCancellation()
            if line.kind == .pause || line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                clips.append(TheatreMixClip(
                    eventIndex: line.eventIndex,
                    kind: .pause,
                    samples: [],
                    rate: 24_000,
                    pauseAfterMs: line.pauseAfterMs,
                    overlapPrevMs: 0,
                    sourceSentence: line.sourceSentence
                ))
                continue
            }

            let voice = Voices.find(line.voiceId, bookID: bookID)
                ?? Voices.find(defaultNarratorID, bookID: bookID)
                ?? Voices.all(for: language, bookID: bookID).first
            guard let voice else { continue }

            let acting = VoiceActing(
                direction: line.direction,
                mood: line.mood,
                utteranceKind: line.kind == .innerOs ? .innerThought : .dialogue,
                voicePersona: line.voicePersona,
                prevContext: line.prevContext
            )
            let speech = try await voice.render(line.text, language: language, acting: acting.isFlat ? nil : acting)
            guard let speech else { continue }
            let samples48k = CastScriptWorker.extractMono48k(speech)
            guard !samples48k.isEmpty else { continue }

            clips.append(TheatreMixClip(
                eventIndex: line.eventIndex,
                kind: line.kind,
                samples: samples48k,
                rate: 48_000,
                pauseAfterMs: line.pauseAfterMs,
                overlapPrevMs: line.overlapPrevMs,
                sourceSentence: line.sourceSentence
            ))
        }

        let mixed = await Self.mixClips(core: core, clips: clips, targetRate: 24_000)
        guard !mixed.samples.isEmpty else {
            throw NSError(domain: "YuyueTheatre", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "本场未能合成有效音频，请检查语音配置后重试")])
        }

        let wavData = Self.encodeFloatMonoWav(samples: mixed.samples, rate: Int(mixed.rate))
        try wavData.write(to: outURL, options: .atomic)
        return try await Self.recordSceneAudio(
            core: core,
            bookID: bookID,
            section: section,
            sceneIndex: sceneIndex,
            audioRelPath: relPath,
            durationMs: mixed.durationMs,
            timings: mixed.timings,
            engineUsed: .l2Sequential
        )
    }

    private static func resolvedVoiceCardID(for sp: TheatreSpeaker) -> String? {
        if let cid = sp.voiceCardId, !cid.isEmpty { return cid }
        if let vid = sp.voiceId, vid.hasPrefix("cloned.") || vid.hasPrefix("card.") { return vid }
        return nil
    }

    /// Attempts native L3 multi-speaker rendering (Seed Audio 1.5, Gemini multi-speaker,
    /// ElevenLabs `/v1/text-to-dialogue/with-timestamps`, or Fish Audio `drama-3`).
    /// Returns `.fallback(reason:)` when keys are absent or the endpoint declines, surfacing an
    /// honest notice while falling back transparently to `L2Sequential`.
    private func tryNativeL3Render(
        core: YuyueCore,
        bookID: String,
        compiled: TheatreCompiledPayload
    ) async -> L3RenderOutcome {
        switch compiled.engine {
        case .seedAudio15:
            guard let key = Self.seedAudioKey,
                  let url = URL(string: "https://fal.run/bytedance/seed-audio-1.5/text-to-audio") else {
                return .fallback(reason: String(localized: "未配置 Seed Audio 1.5（fal.ai）密钥，已改用多音色精编完成"))
            }
            var bodyObj: [String: Any] = [
                "prompt": compiled.scriptText,
                "output_format": "wav",
                "speed": 1.0,
                "volume": 1.0,
                "pitch": 0,
            ]
            var audioURLs: [String] = []
            for sp in compiled.speakerRefs.prefix(6) {
                if let cardID = Self.resolvedVoiceCardID(for: sp),
                   let ref = CardVoice.referenceWavAndText(core: core, bookID: bookID, cardID: cardID) {
                    audioURLs.append("data:audio/wav;base64,\(ref.wav.base64EncodedString())")
                }
            }
            if !audioURLs.isEmpty {
                bodyObj["audio_urls"] = audioURLs
            }
            guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj) else {
                return .fallback(reason: nil)
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 240
            req.setValue("Key \(key)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200 ..< 300).contains(code) else {
                    return .fallback(reason: String(localized: "Seed Audio 返回 HTTP \(code)，已自动改用多音色精编完成"))
                }
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let audioObj = json["audio"] as? [String: Any],
                      let urlStr = audioObj["url"] as? String,
                      let audioURL = URL(string: urlStr) else {
                    return .fallback(reason: String(localized: "Seed Audio 返回格式不完整，已改用多音色精编完成"))
                }
                let (rawAudio, aResp) = try await URLSession.shared.data(from: audioURL)
                let aCode = (aResp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200 ..< 300).contains(aCode), rawAudio.count > 1000 else {
                    return .fallback(reason: String(localized: "Seed Audio 音频拉取失败（HTTP \(aCode)），已改用多音色精编完成"))
                }
                let wav: Data
                if rawAudio.prefix(4) == Data("RIFF".utf8) {
                    wav = rawAudio
                } else if let decoded = try? CloudVoice.decode(rawAudio, ext: "mp3") {
                    let samples = CastScriptWorker.extractMono48k(decoded)
                    guard !samples.isEmpty else { return .fallback(reason: String(localized: "Seed Audio 音频解码为空，已改用多音色精编完成")) }
                    wav = Self.encodeFloatMonoWav(samples: samples, rate: 48_000)
                } else {
                    return .fallback(reason: String(localized: "Seed Audio 音频格式暂不支持解码，已改用多音色精编完成"))
                }
                let durMs = Self.wavDurationMs(wav)
                guard durMs > 0 else { return .fallback(reason: nil) }
                let timings = Self.distributeTimingsProportionally(lines: compiled.lines, totalDurationMs: durMs)
                return .rendered(wav: wav, durationMs: durMs, timings: timings, engine: .seedAudio15)
            } catch {
                return .fallback(reason: String(localized: "Seed Audio 连接异常，已自动改用多音色精编完成"))
            }

        case .gemini38Multi:
            guard let key = Self.geminiTheatreKey, !key.isEmpty else {
                return .fallback(reason: String(localized: "未配置 Gemini 密钥，已改用多音色精编完成"))
            }
            guard !compiled.jsonBody.isEmpty,
                  let bodyData = compiled.jsonBody.data(using: .utf8) else { return .fallback(reason: nil) }
            let model = CloudVoice.Provider.gemini.savedModel.isEmpty
                ? "gemini-3.8-flash-tts"
                : CloudVoice.Provider.gemini.savedModel
            guard let encoded = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encoded):generateContent") else {
                return .fallback(reason: nil)
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 120
            req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200 ..< 300).contains(code) else {
                    return .fallback(reason: String(localized: "Gemini 多角色返回 HTTP \(code)，已自动改用多音色精编完成"))
                }
                let (wav, ext) = try CloudVoice.decodeGeminiAudioResponse(data)
                guard ext == "wav", wav.count > 44 else {
                    return .fallback(reason: String(localized: "Gemini 未返回音频数据，已改用多音色精编完成"))
                }
                let durMs = Self.wavDurationMs(wav)
                let timings = Self.distributeTimingsProportionally(lines: compiled.lines, totalDurationMs: durMs)
                return .rendered(wav: wav, durationMs: durMs, timings: timings, engine: .gemini38Multi)
            } catch {
                return .fallback(reason: String(localized: "Gemini 多角色请求异常，已自动改用多音色精编完成"))
            }

        case .elevenDialogue:
            guard let key = CloudVoice.Provider.elevenlabs.key, !key.isEmpty else {
                return .fallback(reason: String(localized: "未配置 ElevenLabs 密钥，已改用多音色精编完成"))
            }
            guard compiled.speakerRefs.allSatisfy({ ($0.voiceId ?? "").hasPrefix("cloud.elevenlabs.") }) else {
                return .fallback(reason: String(localized: "部分角色未指定 ElevenLabs 音色，已改用多音色精编完成"))
            }
            guard !compiled.jsonBody.isEmpty,
                  let bodyData = compiled.jsonBody.data(using: .utf8),
                  let url = URL(string: "https://api.elevenlabs.io/v1/text-to-dialogue/with-timestamps?output_format=pcm_24000") else {
                return .fallback(reason: nil)
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 120
            req.setValue(key, forHTTPHeaderField: "xi-api-key")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200 ..< 300).contains(code) else {
                    return .fallback(reason: String(localized: "ElevenLabs 对话返回 HTTP \(code)，已自动改用多音色精编完成"))
                }
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let b64 = json["audio_base64"] as? String,
                      let pcm = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                      pcm.count > 1000 else {
                    return .fallback(reason: String(localized: "ElevenLabs 未返回有效音频，已改用多音色精编完成"))
                }
                let wav = CloudVoice.wav(pcm: pcm, rate: 24_000)
                let durMs = Self.wavDurationMs(wav)
                let spokenLines = compiled.lines.filter { $0.kind != .pause && !$0.text.isEmpty }
                var timings: [TheatreEventTiming] = []
                if let segments = json["voice_segments"] as? [[String: Any]], !segments.isEmpty {
                    for seg in segments {
                        guard let inputIdx = seg["dialogue_input_index"] as? Int,
                              spokenLines.indices.contains(inputIdx),
                              let startSec = seg["start_time_seconds"] as? Double,
                              let endSec = seg["end_time_seconds"] as? Double else {
                            continue
                        }
                        let line = spokenLines[inputIdx]
                        let startMs = UInt32(max(0, (startSec * 1000.0).rounded()))
                        let endMs = UInt32(max(Double(startMs + 1), (endSec * 1000.0).rounded()))
                        timings.append(TheatreEventTiming(
                            eventIndex: line.eventIndex,
                            sourceSentence: line.sourceSentence,
                            startMs: startMs,
                            endMs: endMs
                        ))
                    }
                }
                if timings.isEmpty {
                    timings = Self.distributeTimingsProportionally(lines: compiled.lines, totalDurationMs: durMs)
                }
                return .rendered(wav: wav, durationMs: durMs, timings: timings, engine: .elevenDialogue)
            } catch {
                return .fallback(reason: String(localized: "ElevenLabs 请求异常，已自动改用多音色精编完成"))
            }

        case .fishDrama3:
            guard let key = CloudVoice.Provider.fish.key, !key.isEmpty else {
                return .fallback(reason: String(localized: "未配置 Fish Audio 密钥，已改用多音色精编完成"))
            }
            guard !compiled.scriptText.isEmpty,
                  let url = URL(string: "https://api.fish.audio/v1/tts") else {
                return .fallback(reason: nil)
            }
            var bodyObj: [String: Any] = [
                "text": compiled.scriptText,
                "format": "wav",
                "sample_rate": 24000,
            ]
            let fishIDs = compiled.speakerRefs.compactMap { sp -> String? in
                guard let vid = sp.voiceId, vid.hasPrefix("cloud.fish.") else { return nil }
                let stripped = String(vid.dropFirst("cloud.fish.".count))
                return stripped.isEmpty ? nil : stripped
            }
            if fishIDs.count == compiled.speakerRefs.count && !fishIDs.isEmpty {
                bodyObj["reference_id"] = fishIDs
            } else {
                var zeroShotRefs: [[String: String]] = []
                for sp in compiled.speakerRefs {
                    if let cardID = Self.resolvedVoiceCardID(for: sp),
                       let ref = CardVoice.referenceWavAndText(core: core, bookID: bookID, cardID: cardID) {
                        zeroShotRefs.append([
                            "audio": ref.wav.base64EncodedString(),
                            "text": ref.text,
                        ])
                    }
                }
                if !zeroShotRefs.isEmpty {
                    bodyObj["references"] = zeroShotRefs
                }
            }
            guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj) else { return .fallback(reason: nil) }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 180
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("drama-3", forHTTPHeaderField: "model")
            req.httpBody = bodyData
            do {
                let (wav, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200 ..< 300).contains(code) else {
                    return .fallback(reason: String(localized: "Fish 剧场返回 HTTP \(code)，已自动改用多音色精编完成"))
                }
                guard wav.count > 44, wav.prefix(4) == Data("RIFF".utf8) else {
                    return .fallback(reason: String(localized: "Fish 剧场未返回 WAV 音频，已改用多音色精编完成"))
                }
                let durMs = Self.wavDurationMs(wav)
                guard durMs > 0 else { return .fallback(reason: nil) }
                let timings = Self.distributeTimingsProportionally(lines: compiled.lines, totalDurationMs: durMs)
                return .rendered(wav: wav, durationMs: durMs, timings: timings, engine: .fishDrama3)
            } catch {
                return .fallback(reason: String(localized: "Fish 剧场请求异常，已自动改用多音色精编完成"))
            }

        case .qwenAudioNext, .l2Sequential:
            return .fallback(reason: nil)
        }
    }

    // MARK: - Playback & Live Prose Anchor Tracking

    static func playableRelPath(for scene: TheatreScene) -> String? {
        if let rel = scene.audioRelPath, !rel.isEmpty { return rel }
        if let prev = scene.prevAudioRelPath, !prev.isEmpty { return prev }
        return nil
    }

    func play(episode: TheatreEpisode, dataDir: URL, sceneIndex: UInt32 = 0, bookTitle: String? = nil) {
        guard let scene = episode.scenes.first(where: { $0.sceneIndex == sceneIndex }),
              let rel = Self.playableRelPath(for: scene) else { return }
        let url = Self.sceneAudioURL(dataDir: dataDir, bookID: episode.bookId, section: episode.section, relPath: rel)
        guard FileManager.default.fileExists(atPath: url.path) else { return }

        stop()
        NotificationCenter.default.post(name: .yyAudioClaimed, object: self)
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.enableRate = true
            p.rate = playbackRate
            p.prepareToPlay()
            p.play()
            audioPlayer = p
            playbackEpisode = episode
            playbackDataDir = dataDir
            playingBookID = episode.bookId
            if let bookTitle, !bookTitle.isEmpty { playingBookTitle = bookTitle }
            playingSection = episode.section
            playingSceneIndex = sceneIndex
            duration = max(0.1, p.duration)
            currentTime = 0
            isPlaying = true
            updateActiveEvent(for: scene, timeSec: 0)
            claimRemote()
            updateNowPlaying()
            startTickLoop()
        } catch {
            isPlaying = false
        }
    }

    func togglePlayPause(episode: TheatreEpisode, dataDir: URL, bookTitle: String? = nil) {
        if playingBookID == episode.bookId && playingSection == episode.section, let p = audioPlayer {
            if p.isPlaying {
                tickTask?.cancel()
                tickTask = nil
                p.pause()
                isPlaying = false
                updateNowPlaying()
            } else {
                NotificationCenter.default.post(name: .yyAudioClaimed, object: self)
                p.enableRate = true
                p.rate = playbackRate
                p.play()
                isPlaying = true
                claimRemote()
                updateNowPlaying()
                startTickLoop()
            }
            return
        }
        let firstReady = episode.scenes.first(where: { Self.playableRelPath(for: $0) != nil })?.sceneIndex ?? 0
        play(episode: episode, dataDir: dataDir, sceneIndex: firstReady, bookTitle: bookTitle)
    }

    func seekToEvent(episode: TheatreEpisode, dataDir: URL, sceneIndex: UInt32, event: TheatreEvent, bookTitle: String? = nil) {
        if playingBookID != episode.bookId || playingSection != episode.section || playingSceneIndex != sceneIndex || audioPlayer == nil {
            play(episode: episode, dataDir: dataDir, sceneIndex: sceneIndex, bookTitle: bookTitle)
        }
        seek(to: Double(event.startMs) / 1000.0)
    }

    func seek(to seconds: Double) {
        guard let p = audioPlayer else { return }
        let clamped = min(max(0, seconds), max(0, p.duration))
        p.currentTime = clamped
        currentTime = clamped
        if let ep = playbackEpisode, let idx = playingSceneIndex,
           let scene = ep.scenes.first(where: { $0.sceneIndex == idx }) {
            updateActiveEvent(for: scene, timeSec: clamped)
        }
        updateNowPlaying()
    }

    func stop() {
        tickTask?.cancel()
        tickTask = nil
        audioPlayer?.stop()
        audioPlayer = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        playingSceneIndex = nil
        activeEventIndex = nil
        activeSourceSentence = nil
        activeSubtitle = ""
        releaseRemote()
    }

    // MARK: - System Media Controls & Now Playing

    private func claimRemote() {
        guard !ownsRemote else { return }
        ownsRemote = true
        let center = MPRemoteCommandCenter.shared()
        remoteTokens = [
            center.playCommand.addTarget { [weak self] _ in
                MainActor.assumeIsolated { () -> MPRemoteCommandHandlerStatus in
                    guard let self, let ep = self.playbackEpisode, let dir = self.playbackDataDir else { return .commandFailed }
                    if !self.isPlaying { self.togglePlayPause(episode: ep, dataDir: dir) }
                    return .success
                }
            },
            center.pauseCommand.addTarget { [weak self] _ in
                MainActor.assumeIsolated { () -> MPRemoteCommandHandlerStatus in
                    self?.pauseIfPlaying()
                    return .success
                }
            },
            center.togglePlayPauseCommand.addTarget { [weak self] _ in
                MainActor.assumeIsolated { () -> MPRemoteCommandHandlerStatus in
                    guard let self, let ep = self.playbackEpisode, let dir = self.playbackDataDir else { return .commandFailed }
                    self.togglePlayPause(episode: ep, dataDir: dir)
                    return .success
                }
            },
            center.nextTrackCommand.addTarget { [weak self] _ in
                MainActor.assumeIsolated { () -> MPRemoteCommandHandlerStatus in
                    guard let self, let ep = self.playbackEpisode, let dir = self.playbackDataDir, let cur = self.playingSceneIndex,
                          let next = ep.scenes.first(where: { $0.sceneIndex > cur && $0.audioRelPath != nil }) else {
                        return .noSuchContent
                    }
                    self.play(episode: ep, dataDir: dir, sceneIndex: next.sceneIndex)
                    return .success
                }
            },
            center.previousTrackCommand.addTarget { [weak self] _ in
                MainActor.assumeIsolated { () -> MPRemoteCommandHandlerStatus in
                    guard let self, let ep = self.playbackEpisode, let dir = self.playbackDataDir, let cur = self.playingSceneIndex else {
                        return .noSuchContent
                    }
                    if self.currentTime > 3 {
                        self.seek(to: 0)
                        return .success
                    }
                    guard let prev = ep.scenes.last(where: { $0.sceneIndex < cur && $0.audioRelPath != nil }) else {
                        return .noSuchContent
                    }
                    self.play(episode: ep, dataDir: dir, sceneIndex: prev.sceneIndex)
                    return .success
                }
            },
            center.changePlaybackPositionCommand.addTarget { [weak self] event in
                guard let pos = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
                return MainActor.assumeIsolated { () -> MPRemoteCommandHandlerStatus in
                    self?.seek(to: pos.positionTime)
                    return .success
                }
            },
        ]
    }

    private func releaseRemote() {
        guard ownsRemote else { return }
        ownsRemote = false
        let center = MPRemoteCommandCenter.shared()
        let commands: [MPRemoteCommand] = [
            center.playCommand,
            center.pauseCommand,
            center.togglePlayPauseCommand,
            center.nextTrackCommand,
            center.previousTrackCommand,
            center.changePlaybackPositionCommand,
        ]
        for (cmd, token) in zip(commands, remoteTokens) {
            cmd.removeTarget(token)
        }
        remoteTokens.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func updateNowPlaying() {
        guard ownsRemote, let ep = playbackEpisode else { return }
        let sceneTitle = playingSceneIndex.flatMap { idx in ep.scenes.first(where: { $0.sceneIndex == idx })?.title }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: sceneTitle ?? ep.chapterTitle,
            MPMediaItemPropertyAlbumTitle: playingBookTitle.isEmpty ? ep.chapterTitle : "\(playingBookTitle) · \(ep.chapterTitle)",
            MPMediaItemPropertyArtist: String(localized: "语阅声剧"),
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackRate) : 0.0,
        ]
        if let idx = playingSceneIndex {
            info[MPMediaItemPropertyAlbumTrackNumber] = Int(idx + 1)
            info[MPMediaItemPropertyAlbumTrackCount] = ep.scenes.count
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func startTickLoop() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard let self, let p = self.audioPlayer else { return }
                self.currentTime = p.currentTime
                self.duration = max(0.1, p.duration)

                if let ep = self.playbackEpisode, let idx = self.playingSceneIndex,
                   let scene = ep.scenes.first(where: { $0.sceneIndex == idx }) {
                    self.updateActiveEvent(for: scene, timeSec: p.currentTime)
                    if !p.isPlaying && self.isPlaying {
                        if let next = ep.scenes.first(where: { $0.sceneIndex > idx && $0.audioRelPath != nil }),
                           let dir = self.playbackDataDir {
                            self.play(episode: ep, dataDir: dir, sceneIndex: next.sceneIndex)
                        } else {
                            self.isPlaying = false
                            self.updateNowPlaying()
                        }
                        return
                    }
                }
            }
        }
    }

    private func updateActiveEvent(for scene: TheatreScene, timeSec: Double) {
        let ms = UInt32(max(0, timeSec * 1000.0))
        if let ev = scene.events.first(where: { $0.endMs > $0.startMs && ms >= $0.startMs && ms <= $0.endMs })
            ?? scene.events.last(where: { $0.startMs <= ms && !$0.text.isEmpty })
            ?? scene.events.first(where: { !$0.text.isEmpty }) {
            activeEventIndex = ev.eventIndex
            activeSourceSentence = Int(ev.sourceSentence)
            activeSubtitle = ev.text
        } else {
            activeSourceSentence = Int(scene.firstSentence)
        }
    }

    // MARK: - Chapter M4B Export

    func exportM4B(
        core: YuyueCore,
        dataDir: URL,
        bookID: String,
        section: UInt32,
        destinationURL: URL
    ) async throws {
        guard let episode = try core.theatreEpisode(bookId: bookID, section: section),
              !episode.scenes.isEmpty else {
            throw NSError(domain: "YuyueTheatre", code: 2, userInfo: [NSLocalizedDescriptionKey: String(localized: "尚未生成本章声剧")])
        }

        let comp = AVMutableComposition()
        guard let audioTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw NSError(domain: "YuyueTheatre", code: 3, userInfo: [NSLocalizedDescriptionKey: String(localized: "无法创建音轨")])
        }

        var cursor = CMTime.zero
        for scene in episode.scenes {
            guard let rel = scene.audioRelPath else { continue }
            let url = Self.sceneAudioURL(dataDir: dataDir, bookID: bookID, section: section, relPath: rel)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            let assetDur = try await asset.load(.duration)
            if let srcTrack = tracks.first, assetDur.seconds > 0 {
                let range = CMTimeRange(start: .zero, duration: assetDur)
                try audioTrack.insertTimeRange(range, of: srcTrack, at: cursor)
                cursor = CMTimeAdd(cursor, assetDur)
            }
        }

        guard cursor.seconds > 0 else {
            throw NSError(domain: "YuyueTheatre", code: 4, userInfo: [NSLocalizedDescriptionKey: String(localized: "没有可导出的场景音频")])
        }

        guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetAppleM4A) else {
            throw NSError(domain: "YuyueTheatre", code: 5, userInfo: [NSLocalizedDescriptionKey: String(localized: "无法初始化 M4B 导出器")])
        }

        let tmpM4a = FileManager.default.temporaryDirectory.appending(path: "yuyue-theatre-\(UUID().uuidString).m4a")
        try? FileManager.default.removeItem(at: tmpM4a)
        try await session.export(to: tmpM4a, as: .m4a)

        try? FileManager.default.removeItem(at: destinationURL)
        try FileManager.default.moveItem(at: tmpM4a, to: destinationURL)

        try await Self.stampM4B(core: core, bookID: bookID, section: section, m4bPath: destinationURL.path)
    }

    /// Exports multiple ready chapters of `bookID` into a single chapter-marked `.m4b` audiobook.
    func exportBookM4B(
        core: YuyueCore,
        dataDir: URL,
        bookID: String,
        sections: [UInt32],
        destinationURL: URL
    ) async throws {
        let comp = AVMutableComposition()
        guard let audioTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw NSError(domain: "YuyueTheatre", code: 3, userInfo: [NSLocalizedDescriptionKey: String(localized: "无法创建音轨")])
        }

        var cursor = CMTime.zero
        var includedSections: [UInt32] = []
        for sec in sections {
            guard let ep = try? core.theatreEpisode(bookId: bookID, section: sec), !ep.scenes.isEmpty else { continue }
            var addedAny = false
            for scene in ep.scenes {
                guard let rel = scene.audioRelPath else { continue }
                let url = Self.sceneAudioURL(dataDir: dataDir, bookID: bookID, section: sec, relPath: rel)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                let asset = AVURLAsset(url: url)
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                let assetDur = try await asset.load(.duration)
                if let srcTrack = tracks.first, assetDur.seconds > 0 {
                    let range = CMTimeRange(start: .zero, duration: assetDur)
                    try audioTrack.insertTimeRange(range, of: srcTrack, at: cursor)
                    cursor = CMTimeAdd(cursor, assetDur)
                    addedAny = true
                }
            }
            if addedAny { includedSections.append(sec) }
        }

        guard cursor.seconds > 0, !includedSections.isEmpty else {
            throw NSError(domain: "YuyueTheatre", code: 4, userInfo: [NSLocalizedDescriptionKey: String(localized: "没有可导出的章节音频")])
        }

        guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetAppleM4A) else {
            throw NSError(domain: "YuyueTheatre", code: 5, userInfo: [NSLocalizedDescriptionKey: String(localized: "无法初始化 M4B 导出器")])
        }

        let tmpM4a = FileManager.default.temporaryDirectory.appending(path: "yuyue-theatre-book-\(UUID().uuidString).m4a")
        try? FileManager.default.removeItem(at: tmpM4a)
        try await session.export(to: tmpM4a, as: .m4a)

        try? FileManager.default.removeItem(at: destinationURL)
        try FileManager.default.moveItem(at: tmpM4a, to: destinationURL)

        try await Self.stampBookM4B(core: core, bookID: bookID, sections: includedSections, m4bPath: destinationURL.path)
    }

    // MARK: - Concurrent Rust Core Bridges & WAV Helpers

    @concurrent nonisolated private static func makeScriptPartPrompt(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        partIndex: UInt32,
        engine: TheatreEngine,
        directorNote: String?
    ) async throws -> TheatreScriptPrompt? {
        try core.theatreScriptPartPrompt(
            bookId: bookID,
            section: section,
            partIndex: partIndex,
            engine: engine,
            directorNote: directorNote
        )
    }

    @concurrent nonisolated private static func applyScriptPart(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        partIndex: UInt32,
        engine: TheatreEngine,
        llmOutput: String,
        slots: [CastVoiceSlot],
        defaultNarratorID: String
    ) async throws -> TheatreEpisode {
        try core.theatreApplyScriptPart(
            bookId: bookID,
            section: section,
            partIndex: partIndex,
            engine: engine,
            llmOutput: llmOutput,
            voices: slots,
            defaultNarratorVoice: defaultNarratorID
        )
    }

    @concurrent nonisolated private static func resolveVoices(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        slots: [CastVoiceSlot],
        defaultNarratorID: String
    ) async throws -> TheatreEpisode {
        try core.theatreResolveVoices(
            bookId: bookID,
            section: section,
            voices: slots,
            defaultNarratorVoice: defaultNarratorID
        )
    }

    @concurrent nonisolated private static func makeRetakePrompt(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        sceneIndex: UInt32,
        userNote: String
    ) async throws -> TheatreScriptPrompt {
        try core.theatreRetakeScenePrompt(
            bookId: bookID,
            section: section,
            sceneIndex: sceneIndex,
            userNote: userNote
        )
    }

    @concurrent nonisolated private static func applyRetake(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        sceneIndex: UInt32,
        llmOutput: String,
        slots: [CastVoiceSlot],
        defaultNarratorID: String
    ) async throws -> TheatreEpisode {
        try core.theatreApplyRetakeScene(
            bookId: bookID,
            section: section,
            sceneIndex: sceneIndex,
            llmOutput: llmOutput,
            voices: slots,
            defaultNarratorVoice: defaultNarratorID
        )
    }

    @concurrent nonisolated private static func compileScene(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        sceneIndex: UInt32,
        engine: TheatreEngine
    ) async throws -> TheatreCompiledPayload {
        try core.theatreCompileScene(bookId: bookID, section: section, sceneIndex: sceneIndex, engine: engine)
    }

    @concurrent nonisolated private static func mixClips(
        core: YuyueCore,
        clips: [TheatreMixClip],
        targetRate: UInt32
    ) async -> TheatreMixOutput {
        core.theatreMixScenePcm(clips: clips, targetRate: targetRate)
    }

    @concurrent nonisolated private static func recordSceneAudio(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        sceneIndex: UInt32,
        audioRelPath: String,
        durationMs: UInt32,
        timings: [TheatreEventTiming],
        engineUsed: TheatreEngine
    ) async throws -> TheatreEpisode {
        try core.theatreRecordSceneAudio(
            bookId: bookID,
            section: section,
            sceneIndex: sceneIndex,
            audioRelPath: audioRelPath,
            durationMs: durationMs,
            timings: timings,
            engineUsed: engineUsed
        )
    }

    @concurrent nonisolated private static func stampM4B(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        m4bPath: String
    ) async throws {
        try core.theatreStampM4b(bookId: bookID, section: section, m4bPath: m4bPath)
    }

    @concurrent nonisolated private static func stampBookM4B(
        core: YuyueCore,
        bookID: String,
        sections: [UInt32],
        m4bPath: String
    ) async throws {
        try core.theatreStampBookM4b(bookId: bookID, sections: sections, m4bPath: m4bPath)
    }

    private nonisolated static func encodeFloatMonoWav(samples: [Float], rate: Int) -> Data {
        var pcm = Data(capacity: samples.count * 2)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            var v = Int16(clamped * 32767.0).littleEndian
            withUnsafeBytes(of: &v) { pcm.append(contentsOf: $0) }
        }
        return CloudVoice.wav(pcm: pcm, rate: rate)
    }

    private nonisolated static func wavDurationMs(_ wav: Data) -> UInt32 {
        guard wav.count > 44 else { return 0 }
        let sampleRate = wav.subdata(in: 24 ..< 28).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        let channels = wav.subdata(in: 22 ..< 24).withUnsafeBytes { $0.load(as: UInt16.self).littleEndian }
        let bits = wav.subdata(in: 34 ..< 36).withUnsafeBytes { $0.load(as: UInt16.self).littleEndian }
        let bps = max(1, Int(sampleRate) * Int(max(1, channels)) * Int(max(8, bits) / 8))
        let dataBytes = max(0, wav.count - 44)
        return UInt32((dataBytes * 1000) / bps)
    }

    private nonisolated static func distributeTimingsProportionally(
        lines: [TheatreCompiledLine],
        totalDurationMs: UInt32
    ) -> [TheatreEventTiming] {
        guard !lines.isEmpty, totalDurationMs > 0 else { return [] }
        let weights = lines.map { max(1, $0.text.count) }
        let totalWeight = Double(weights.reduce(0, +))
        var cursor: Double = 0
        return zip(lines, weights).map { line, w in
            let span = (Double(w) / totalWeight) * Double(totalDurationMs)
            let start = UInt32(cursor.rounded())
            cursor += span
            let end = UInt32(min(Double(totalDurationMs), cursor.rounded()))
            return TheatreEventTiming(
                eventIndex: line.eventIndex,
                sourceSentence: line.sourceSentence,
                startMs: start,
                endMs: max(start + 1, end)
            )
        }
    }
}

#if DEBUG
extension TheatreWorker {
    /// Generates a gentle, valid mono 24 kHz 16-bit PCM WAV file so UI preview playback works offline with zero keys.
    nonisolated static func writeDemoWav(to url: URL, durationSec: Double, baseFreq: Double) throws -> UInt32 {
        let rate = 24_000
        let count = max(rate, Int(Double(rate) * durationSec))
        let dataBytes = count * 2
        var wav = Data(capacity: 44 + dataBytes)
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        wav.append(contentsOf: "RIFF".utf8)
        appendLE(UInt32(36 + dataBytes))
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(UInt16(1))
        appendLE(UInt32(rate))
        appendLE(UInt32(rate * 2))
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        appendLE(UInt32(dataBytes))
        for i in 0 ..< count {
            let t = Double(i) / Double(rate)
            let env = exp(-t * 1.4) * 0.06
            let s = (sin(2.0 * .pi * baseFreq * t) + 0.5 * sin(2.0 * .pi * (baseFreq * 1.5) * t)) * env
            let sample = Int16(max(-32767, min(32767, Int(s * 32767.0))))
            appendLE(sample)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try wav.write(to: url, options: .atomic)
        return UInt32((count * 1000) / rate)
    }

    @discardableResult
    private func runDemoChapterPipeline(
        core: YuyueCore,
        dataDir: URL,
        bookID: String,
        section: UInt32,
        engine: TheatreEngine,
        directorNote: String?
    ) async -> Bool {
        let key = Self.episodeKey(bookID: bookID, section: section)
        let detail = try? core.book(id: bookID)
        let sents = (try? core.sentences(bookId: bookID, section: section)) ?? []
        let chars = (try? core.castCharacters(bookId: bookID, uptoSection: section)) ?? []
        let chTitle = detail?.sections[safe: Int(section)]?.title
            ?? detail?.toc.first(where: { $0.section == section })?.title
            ?? "第 \(section + 1) 章"
        do {
            try await Task.sleep(for: .milliseconds(750))
            try Task.checkCancellation()

            let sceneCount = min(4, max(2, sents.count / 3))
            let perScene = max(1, (sents.count + sceneCount - 1) / sceneCount)
            let keepBgm = !(directorNote?.contains("不要背景配乐") ?? false)
            let speakers: [TheatreSpeaker] = [
                TheatreSpeaker(id: "narrator", charId: nil, name: "旁白", gender: .m, age: .middle, voicePersona: "温润平实", voiceId: nil, voiceCardId: nil)
            ] + chars.prefix(4).enumerated().map { idx, ch in
                TheatreSpeaker(id: "s\(idx + 1)", charId: ch.id, name: ch.name, gender: ch.gender, age: ch.age, voicePersona: ch.voicePersona, voiceId: ch.voiceOverride, voiceCardId: nil)
            }

            var scenes: [TheatreScene] = []
            for idx in 0 ..< sceneCount {
                let lo = min(sents.count, idx * perScene)
                let hi = min(sents.count, lo + perScene)
                let slice = lo < hi ? Array(sents[lo ..< hi]) : [chTitle]
                var events: [TheatreEvent] = []
                for (ei, raw) in slice.enumerated() {
                    let isQuote = raw.contains("“") || raw.contains("「")
                    let sp = isQuote && speakers.count > 1 ? speakers[1 + (ei % (speakers.count - 1))] : speakers[0]
                    events.append(TheatreEvent(
                        eventIndex: UInt32(ei),
                        kind: isQuote ? .dialogue : .narration,
                        speakerId: sp.id,
                        text: raw,
                        direction: isQuote ? (ei % 2 == 0 ? "轻声试探" : "带笑回应") : "",
                        mood: isQuote ? (ei % 2 == 0 ? .warm : .happy) : .neutral,
                        sourceSentence: UInt32(lo + ei),
                        durationHintMs: 2800,
                        startMs: UInt32(ei * 2600),
                        endMs: UInt32((ei + 1) * 2600)
                    ))
                }
                let sTitle = "第 \(idx + 1) 幕 · \(slice.first.map { String($0.prefix(8)) } ?? chTitle)"
                scenes.append(TheatreScene(
                    sceneIndex: UInt32(idx),
                    title: sTitle,
                    firstSentence: UInt32(lo),
                    lastSentence: UInt32(max(lo, hi - 1)),
                    acousticSpace: "木构厅堂 · 柔和近场",
                    ambienceCue: "微风拂过檐角与轻缓衣袂声",
                    bgmCue: keepBgm ? "古筝轻弦（克制铺底）" : nil,
                    speakers: speakers,
                    events: events,
                    estimatedSecs: UInt32(max(8, events.count * 3)),
                    durationMs: 0,
                    audioRelPath: nil,
                    stemsRelDir: nil,
                    engineUsed: nil,
                    prevAudioRelPath: nil,
                    prevDurationMs: 0,
                    prevEvents: [],
                    prevEngineUsed: nil,
                    retakeNote: nil
                ))
            }

            var episode = TheatreEpisode(
                bookId: bookID,
                section: section,
                chapterTitle: chTitle,
                status: .rendering,
                engine: engine,
                errorMessage: nil,
                scenes: scenes,
                totalDurationMs: 0,
                updatedAt: Int64(Date().timeIntervalSince1970)
            )
            try core.theatreSaveEpisode(bookId: bookID, episode: episode)
            NotificationCenter.default.post(name: Self.updated, object: key)

            for idx in 0 ..< episode.scenes.count {
                try Task.checkCancellation()
                jobStates[key] = .rendering(done: idx, total: episode.scenes.count, sceneTitle: episode.scenes[idx].title)
                NotificationCenter.default.post(name: Self.updated, object: key)
                try await Task.sleep(for: .milliseconds(1150))
                try Task.checkCancellation()

                let rel = "scene_\(idx).wav"
                let url = Self.sceneAudioURL(dataDir: dataDir, bookID: bookID, section: section, relPath: rel)
                let dur = try Self.writeDemoWav(to: url, durationSec: Double(max(6, episode.scenes[idx].events.count * 3)), baseFreq: 261.6 + Double(idx) * 33.0)
                let evCount = max(1, episode.scenes[idx].events.count)
                let step = dur / UInt32(evCount)
                for ei in episode.scenes[idx].events.indices {
                    episode.scenes[idx].events[ei].startMs = UInt32(ei) * step
                    episode.scenes[idx].events[ei].endMs = min(dur, UInt32(ei + 1) * step)
                }
                episode.scenes[idx].durationMs = dur
                episode.scenes[idx].audioRelPath = rel
                episode.scenes[idx].engineUsed = engine
                episode.totalDurationMs = episode.scenes.reduce(0) { $0 + $1.durationMs }
                episode.updatedAt = Int64(Date().timeIntervalSince1970)
                if idx == episode.scenes.count - 1 { episode.status = .ready }
                try core.theatreSaveEpisode(bookId: bookID, episode: episode)
                NotificationCenter.default.post(name: Self.updated, object: key)
            }
            jobStates[key] = .idle
            if playingBookID == bookID && playingSection == section {
                playbackEpisode = episode
            }
            return true
        } catch {
            jobStates[key] = .idle
            return false
        }
    }

    private func runDemoRetake(
        core: YuyueCore,
        dataDir: URL,
        bookID: String,
        section: UInt32,
        sceneIndex: UInt32,
        userNote: String
    ) async {
        let key = Self.episodeKey(bookID: bookID, section: section)
        do {
            try await Task.sleep(for: .milliseconds(2100))
            try Task.checkCancellation()
            guard var ep = try core.theatreEpisode(bookId: bookID, section: section),
                  let idx = ep.scenes.firstIndex(where: { $0.sceneIndex == sceneIndex }) else {
                jobStates[key] = .idle
                return
            }
            let sc = ep.scenes[idx]
            if sc.prevAudioRelPath == nil, let oldRel = sc.audioRelPath {
                ep.scenes[idx].prevAudioRelPath = oldRel
                ep.scenes[idx].prevDurationMs = sc.durationMs
                ep.scenes[idx].prevEvents = sc.events
                ep.scenes[idx].prevEngineUsed = sc.engineUsed ?? ep.engine
            }
            let v2Rel = "scene_\(sceneIndex)_v2.wav"
            let url = Self.sceneAudioURL(dataDir: dataDir, bookID: bookID, section: section, relPath: v2Rel)
            let dur = try Self.writeDemoWav(to: url, durationSec: max(6.0, Double(sc.durationMs) / 1000.0), baseFreq: 329.6)
            ep.scenes[idx].audioRelPath = v2Rel
            ep.scenes[idx].durationMs = dur
            ep.scenes[idx].retakeNote = userNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "第 2 版微调演示" : userNote
            if userNote.contains("不要背景配乐") { ep.scenes[idx].bgmCue = nil }
            ep.updatedAt = Int64(Date().timeIntervalSince1970)
            try core.theatreSaveEpisode(bookId: bookID, episode: ep)
            jobStates[key] = .idle
            if playingBookID == bookID && playingSection == section {
                playbackEpisode = ep
            }
        } catch {
            jobStates[key] = .idle
        }
    }
}
#endif
