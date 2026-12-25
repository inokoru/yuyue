import AVFoundation
import MediaPlayer
import os
import YuyueCore
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Reads a book aloud one sentence at a time, for every voice alike.
///
/// A sentence is rendered to audio before it plays, so its length is known exactly and the
/// reader's ink line keeps pace with the voice. Two sentences are kept rendered ahead, so
/// sentences and chapters follow one another without a gap. Speed is applied while playing,
/// so changing it takes effect at once. The lock screen shows the book and takes play, pause,
/// next and previous sentence.
@Observable
final class Player {
    private nonisolated static let logger = Logger(subsystem: "app.yuyue", category: "Player")

    enum State { case stopped, loading, playing, paused }

    nonisolated enum FailureKind: Equatable, Sendable {
        /// A TTS voice or provider failed while rendering speech.
        case voice
        /// Audio session activation or AVAudioEngine startup failed; switching voices won't help.
        case audioOutput
        /// The book or remaining range contains no speakable text.
        case noSpeakableText
        /// No system voice is installed for the current language.
        case missingSystemVoice
    }

    nonisolated enum FailureAction: Equatable, Sendable {
        case switchToSystemVoice
        case retry
        case dismissOnly
    }

    nonisolated static func resolveFailureAction(
        kind: FailureKind,
        usingSystemVoice: Bool
    ) -> FailureAction {
        switch kind {
        case .voice:
            return usingSystemVoice ? .retry : .switchToSystemVoice
        case .audioOutput:
            return .retry
        case .noSpeakableText, .missingSystemVoice:
            return .dismissOnly
        }
    }

    /// A sentence of the book.
    nonisolated struct Spot: Equatable, Hashable, Sendable {
        var section: UInt32
        var sentence: Int

        var position: Position { Position(section: section, sentence: UInt32(max(0, sentence))) }
    }

    private(set) var state = State.stopped {
        didSet {
            #if os(iOS)
            guard state != oldValue else { return }
            if state == .loading {
                // Let in-flight speech finish preparing while the audio queue is empty.
                loadingTime = BackgroundTime(name: "Prepare spoken audio")
            } else {
                loadingTime?.end()
                loadingTime = nil
            }
            #endif
        }
    }
    /// The sentence being read or paused on.
    private(set) var spot: Spot?
    /// Speed, 0.5–3.
    var rate: Float = 1 {
        didSet { if rate != oldValue { rateChanged(from: oldValue) } }
    }
    /// Per-book independent listening volume (defaults to following system volume).
    private(set) var followSystemVolume: Bool = true
    private(set) var bookVolume: Float = BookVolumeStore.defaultVolume
    @ObservationIgnored private var lastNonZeroVolume: Float = BookVolumeStore.defaultRestoreVolume

    private var currentBookVolumeState: BookVolumeState {
        BookVolumeState(followSystem: followSystemVolume, volume: bookVolume)
    }

    private func applyNodeVolume() {
        guard let node = _node, let boostEQ = _boostEQ else { return }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "debugMute") {
            node.volume = 0
            boostEQ.globalGain = 0
            boostEQ.bypass = true
            return
        }
        #endif
        let resolved = BookVolumeStore.resolvePlaybackGain(state: currentBookVolumeState)
        node.volume = resolved.linearVolume
        let db = resolved.boostDb
        boostEQ.globalGain = db
        boostEQ.bypass = db <= 0.01
    }

    /// Switch whether this book follows system media volume (`true`) or uses its own level.
    func setFollowSystemVolume(_ follow: Bool) {
        guard followSystemVolume != follow else { return }
        followSystemVolume = follow
        BookVolumeStore.save(bookID: detail.summary.id, state: currentBookVolumeState)
        applyNodeVolume()
    }

    /// Set this book's independent volume (`0...1`), automatically turning off「跟随系统」.
    func setBookVolume(_ value: Float) {
        let clamped = BookVolumeStore.clamp(value)
        followSystemVolume = false
        bookVolume = clamped
        if clamped >= BookVolumeStore.minRestoreVolume { lastNonZeroVolume = clamped }
        BookVolumeStore.save(bookID: detail.summary.id, state: currentBookVolumeState)
        applyNodeVolume()
    }

    /// Toggle mute for this book or restore its last audible volume.
    func toggleMute() {
        let result = BookVolumeStore.toggleMute(current: currentBookVolumeState, lastNonZero: lastNonZeroVolume)
        followSystemVolume = result.state.followSystem
        bookVolume = result.state.clampedVolume
        lastNonZeroVolume = result.remembered
        BookVolumeStore.save(bookID: detail.summary.id, state: currentBookVolumeState)
        applyNodeVolume()
    }
    var failure: String? {
        didSet {
            if failure == nil {
                failureKind = .voice
                failedWithSystemVoice = false
            }
        }
    }
    private(set) var failureKind: FailureKind = .voice
    private(set) var failedWithSystemVoice = false

    var failureAction: FailureAction {
        Self.resolveFailureAction(kind: failureKind, usingSystemVoice: failedWithSystemVoice)
    }
    /// 设备过热（`.critical`）回退系统声音时在朗读面板顶部温和告知，进下一章恢复后自动消失。
    private(set) var thermalNotice: String?
    /// 离线默认旁白在播放/暂停期间下载完成后，提供给用户确认切换的候选声音（不自动静默切声）。
    private(set) var readyOfflineVoice: (any Voice)?
    /// 睡眠定时: when to stop on its own. It always stops between sentences.
    var sleep = Sleep.off {
        didSet { if sleep != oldValue { sleepChanged(from: oldValue) } }
    }
    /// Where the timer was set: offered the next time the book opens (回到昨晚).
    @ObservationIgnored private(set) var sleepFrom: Spot?
    /// The last 20 seconds of a timer: the voice fading; a key or a shake gives 10 minutes more.
    private(set) var fading = false
    @ObservationIgnored private var fadeTask: Task<Void, Never>?
    /// 逐句朗读模式：每句读完自动停在原句，高亮保留在刚读完的句子上。
    nonisolated static let stepModeKey = "listen.stepBySentence"
    var stepMode: Bool = UserDefaults.standard.bool(forKey: Player.stepModeKey) {
        didSet {
            guard stepMode != oldValue else { return }
            UserDefaults.standard.set(stepMode, forKey: Self.stepModeKey)
            onStepModeChanged?(stepMode)
            if stepMode {
                if state == .playing || state == .loading {
                    pruneStagedForStepMode()
                    render()
                }
            } else {
                preRenderedNext = nil
                if state == .playing || state == .loading {
                    render()
                }
            }
        }
    }
    /// True when paused cleanly at the end of a completed sentence (e.g. step-by-sentence mode).
    private(set) var pausedAtSentenceEnd = false
    /// Last completed sentence duration in ms (at current speed), kept so the ink line stays drawn.
    @ObservationIgnored private var lastCompletedDurationMs: Double = 0
    /// Pre-rendered next sentence stashed across a step-mode pause for zero-latency Next playback.
    @ObservationIgnored private var preRenderedNext: Line?
    /// Most recently played sentence buffer, kept so ReplayCurrent (← / Space at sentence end) replays in 0ms.
    @ObservationIgnored private var lastPlayedLine: Line?

    /// 有声书: the narrator's recording of the book, read instead of a voice where it has the
    /// sentence. Sentences it doesn't have are read by the voice (用朗读补上).
    @ObservationIgnored var recording: Recording?
    /// Where the first sentence starts when it isn't its own start (搜索 found a word in it).
    @ObservationIgnored private var startWord: (Spot, Double)?
    /// 原声: listening to the recording rather than a voice.
    var usesRecording = true {
        didSet {
            if usesRecording != oldValue {
                invalidateRenderedSpeech()
                restartHere()
            }
        }
    }
    /// Whether the narrator is reading now.
    var narrated: Bool { recording != nil && usesRecording }
    /// 有声书: what the map says — sentences to pass, talk not in the book to play or pass.
    @ObservationIgnored var guide: RecordingGuide?
    /// Talk in the recording that isn't in the book, being played now.
    private(set) var extraPlaying: ExtraSpan?
    /// 片头 passed as listening began, for the capsule to offer it for 5 seconds.
    private(set) var skippedHead: ExtraSpan?
    /// Play the 片头 before the next sentence, once.
    @ObservationIgnored private var wantHead = false

    /// What is read, one section after another: a book's chapters from the core, or a PDF's
    /// pages, each a section of its own.
    struct Script {
        var sentences: (UInt32) -> [String]
        /// The next section with something to read, and the one before.
        var next: (UInt32) -> UInt32?
        var previous: (UInt32) -> UInt32?
        var language: (UInt32) -> String
        /// What the lock screen calls the section.
        var title: (UInt32) -> String?
        /// 播客: the voice for one sentence (its host's); none reads the whole book in one voice.
        var voice: ((UInt32, Int, String) -> (any Voice)?)? = nil

        static func book(_ core: YuyueCore, _ detail: BookDetail) -> Script {
            let id = detail.summary.id
            return Script(
                sentences: { (try? core.spokenSentences(bookId: id, section: $0)) ?? [] },
                next: { (try? core.nextSection(bookId: id, section: $0, speech: true)) ?? nil },
                previous: { (try? core.previousSection(bookId: id, section: $0, speech: true)) ?? nil },
                language: { i in detail.sections.indices.contains(Int(i)) ? detail.sections[Int(i)].lang : detail.summary.language },
                title: { detail.chapterTitle(for: $0) })
        }
    }

    nonisolated enum Sleep: Equatable, Sendable {
        case off
        /// 本句读完
        case sentence
        /// 本章结束
        case chapter
        /// After some minutes: the moment to stop.
        case until(Date, minutes: Int)
    }

    nonisolated enum PlayedAction: Equatable, Sendable {
        case sleepAt(Spot)
        case pauseAtDone(Spot)
        case advance
    }

    var controlPlayState: SentencePlayState {
        switch state {
        case .stopped: .stopped
        case .loading: .loading
        case .playing: .playing
        case .paused: pausedAtSentenceEnd ? .pausedAtEnd : .pausedMid
        }
    }

    /// The ink line: the sentence, its length and how much of it has been read (both in ms at
    /// the current speed), and whether it is moving.
    @ObservationIgnored var onSentence: ((Spot, Double, Double, Bool) -> Void)?
    #if os(iOS)
    @ObservationIgnored var onStartPlayback: (() -> Void)?
    #endif
    /// Fires strictly when a sentence buffer finishes playing through (never on seek or pause).
    @ObservationIgnored var onSentenceCompleted: ((Spot) -> Void)?
    @ObservationIgnored var onStop: (() -> Void)?
    /// The book was read to its last sentence (after `onStop`): 连着听 moves on to the next episode.
    @ObservationIgnored var onFinish: (() -> Void)?
    /// The sleep timer stopped the voice, paused on this sentence.
    @ObservationIgnored var onSleep: ((Spot) -> Void)?
    /// 双击耳机 (下一曲 to the headphones): the sentence just heard, to highlight.
    @ObservationIgnored var onMarkHeard: ((Spot) -> Void)?
    /// Smart Rewind fired after a long pause (≥ 90s): gentle feedback to the UI.
    @ObservationIgnored var onSmartRewind: (() -> Void)?
    /// The listener explicitly jumped to another sentence (skip / skipExtra).
    @ObservationIgnored var onSkip: (() -> Void)?
    /// Notifies the reader WebView when step-by-sentence mode toggles so mouse sentence taps fire without delay.
    @ObservationIgnored var onStepModeChanged: ((Bool) -> Void)?

    @ObservationIgnored private let detail: BookDetail
    /// 《书名》, for the 换声音 panel's 试听 line.
    var bookTitle: String { detail.summary.title }
    @ObservationIgnored private let script: Script
    /// CoreAudio graph is created lazily on first playback so opening a book/PDF never stalls on HAL init.
    @ObservationIgnored private var _engine: AVAudioEngine?
    @ObservationIgnored private var _node: AVAudioPlayerNode?
    @ObservationIgnored private var _speed: AVAudioUnitTimePitch?
    @ObservationIgnored private var _boostEQ: AVAudioUnitEQ?
    @ObservationIgnored private var engineConfigObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var configChangeRestartTask: Task<Void, Never>?

    @discardableResult
    private func ensureAudioGraph() -> (engine: AVAudioEngine, node: AVAudioPlayerNode, speed: AVAudioUnitTimePitch, boostEQ: AVAudioUnitEQ) {
        if let _engine, let _node, let _speed, let _boostEQ {
            return (_engine, _node, _speed, _boostEQ)
        }
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        let speed = AVAudioUnitTimePitch()
        let boostEQ = AVAudioUnitEQ(numberOfBands: 0)
        engine.attach(node)
        engine.attach(speed)
        engine.attach(boostEQ)
        engine.connect(node, to: speed, format: Speech.format)
        engine.connect(speed, to: boostEQ, format: Speech.format)
        engine.connect(boostEQ, to: engine.mainMixerNode, format: Speech.format)
        speed.rate = min(3, max(0.5, rate))
        _engine = engine
        _node = node
        _speed = speed
        _boostEQ = boostEQ
        applyNodeVolume()
        engineConfigObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // The output changed (headphones, AirPlay, Bluetooth profile): tear down the stale graph
            // and restart cleanly once concurrent route/interruption notifications have settled.
            MainActor.assumeIsolated { self?.handleEngineConfigurationChange() }
        }
        return (engine, node, speed, boostEQ)
    }

    private func teardownAudioGraph() {
        if let engineConfigObserver {
            NotificationCenter.default.removeObserver(engineConfigObserver)
            self.engineConfigObserver = nil
        }
        _node?.stop()
        _engine?.stop()
        _engine?.reset()
        _engine = nil
        _node = nil
        _speed = nil
        _boostEQ = nil
    }

    /// Moves buffers already handed to an invalidated `AVAudioPlayerNode` back to `staged` so
    /// a freshly rebuilt audio graph replays them instead of stalling silently.
    private func requeueQueuedIntoStaged() {
        guard !queued.isEmpty else { return }
        generation += 1
        let replayable = queued.filter(\.canReplay)
        if !replayable.isEmpty {
            staged.insert(contentsOf: replayable, at: 0)
        }
        queued = []
        scheduledFrames = 0
        started = false
        heard = 0
        resumedAt = nil
    }

    private func handleEngineConfigurationChange() {
        teardownAudioGraph()
        requeueQueuedIntoStaged()
        guard state == .playing || state == .loading else { return }
        scheduleConfigChangeRestart()
    }

    private func scheduleConfigChangeRestart() {
        configChangeRestartTask?.cancel()
        configChangeRestartTask = Task { [weak self] in
            // Coalesce burst Bluetooth route changes and let simultaneous route-unavailable or
            // audio-interruption pause notifications run first before attempting engine restart.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.configChangeRestartTask = nil
            guard self.state == .playing || self.state == .loading else { return }
            self.restartHere()
        }
    }

    #if os(iOS)
    private func handleMediaServicesReset() {
        Self.logger.warning("AVAudioSession mediaServicesWereReset received; tearing down audio graph")
        teardownAudioGraph()
        requeueQueuedIntoStaged()
        guard state == .playing || state == .loading else { return }
        scheduleConfigChangeRestart()
    }
    #endif

    private struct Line {
        let spot: Spot
        let speech: Speech
        var canReplay = true
        /// The recording's own talk after `spot`, not in the book.
        var extra: ExtraSpan? = nil
        /// The ink finishes at the end of speech, before any requested pause.
        var spokenSeconds: Double? = nil
        var startFrame: Int64 = 0
    }

    /// Bumped whenever the queue is thrown away, so late callbacks for it are ignored.
    @ObservationIgnored private var generation = 0
    /// Bumped whenever staged/in-flight rendering is discarded without stopping the playing node.
    @ObservationIgnored private var renderToken = 0
    /// Sentences handed to the audio node, in order; the first is the one playing.
    @ObservationIgnored private var queued: [Line] = []
    /// Sentences already rendered ahead in memory, waiting to be handed to the audio node.
    @ObservationIgnored private var staged: [Line] = []
    /// Whether the first queued sentence has started.
    @ObservationIgnored private var started = false
    @ObservationIgnored private var nextToRender: Spot?
    @ObservationIgnored private var renderingSpot: Spot?
    @ObservationIgnored private var rendering: Task<Void, Never>?
    /// Seconds of the playing sentence's audio heard before the last resume.
    @ObservationIgnored private var heard: Double = 0
    @ObservationIgnored private var resumedAt: Date?
    @ObservationIgnored private var scheduledFrames: Int64 = 0
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var lastReportSpot: Spot?
    @ObservationIgnored private var lastReportElapsedMs: Double = 0
    @ObservationIgnored private var lastReportAt: Date?
    @ObservationIgnored private var lastReportPlaying = false
    /// Timestamp when playback was paused, used for Smart Rewind on resume after a long break.
    @ObservationIgnored private var pausedAt: Date?
    @ObservationIgnored private var buffering = Buffering.standard
    /// Pause duration (seconds) after which Smart Rewind gently replays/backs up one sentence.
    private static let smartRewindThreshold: TimeInterval = 90
    @ObservationIgnored private var texts: [UInt32: [String]] = [:]
    @ObservationIgnored private var sectionCharPrefixes: [UInt32: [Int]] = [:]
    @ObservationIgnored private var voices: [String: (any Voice)?] = [:]
    /// 上一次因朗读出错而停下时的位置，供「重试」或「换成系统声音」后从原地续播。
    @ObservationIgnored private var failedSpot: Spot?
    /// Resolved character speaker name per sentence for caption / UI display.
    @ObservationIgnored private var speakerNames: [Spot: String] = [:]
    @ObservationIgnored private var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    @ObservationIgnored private var fetchingAhead: (section: UInt32, sentence: Int, voice: String, task: Task<Void, Never>)?
    /// Sliding prefetch window for paid cloud voices: keeps the next few sentences warm
    /// without billing for the entire rest of the chapter on a quick preview or early stop.
    private static let cloudPrefetchWindow = 4
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var remoteTargets: [(MPRemoteCommand, Any)] = []
    #if os(iOS)
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var loadingTime: BackgroundTime?
    #endif
    private static weak var remoteOwner: Player?
    private static let nodeAhead = 2

    /// For multi-voice cast & playback plans.
    @ObservationIgnored private let core: YuyueCore

    init(core: YuyueCore, detail: BookDetail, script: Script? = nil) {
        self.detail = detail
        self.core = core
        self.script = script ?? .book(core, detail)
        let savedVol = BookVolumeStore.load(bookID: detail.summary.id)
        followSystemVolume = savedVol.followSystem
        bookVolume = savedVol.clampedVolume
        lastNonZeroVolume = savedVol.clampedVolume >= BookVolumeStore.minRestoreVolume
            ? savedVol.clampedVolume
            : BookVolumeStore.defaultRestoreVolume
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.thermalChanged() }
        })
        observers.append(center.addObserver(forName: LiveVoiceModel.ready, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.liveVoiceBecameReady() }
        })
        observers.append(center.addObserver(forName: ClonedVoices.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.state == .stopped else { return }
                self.voices.removeAll()
            }
        })
        observers.append(center.addObserver(forName: .yyAudioClaimed, object: nil, queue: .main) { [weak self] note in
            let isOther = (note.object as AnyObject?) !== self
            MainActor.assumeIsolated {
                guard let self, isOther else { return }
                if self.state == .playing || self.state == .loading { self.pause() }
                self.releaseRemote()
            }
        })
        observers.append(center.addObserver(forName: CastScriptWorker.updated, object: nil, queue: .main) { [weak self] note in
            let targetBook = note.object as? String
            MainActor.assumeIsolated {
                guard let self, targetBook == nil || targetBook == self.detail.summary.id else { return }
                self.rolesChanged()
            }
        })
        observers.append(center.addObserver(forName: KokoroModel.ready, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.liveVoiceBecameReady() }
        })
        observers.append(center.addObserver(forName: NeuTtsModel.ready, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.liveVoiceBecameReady() }
        })
        observers.append(center.addObserver(forName: Player.voicePreferenceChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.readyOfflineVoice = nil
                self.invalidateRenderedSpeech()
                self.voices.removeAll()
                self.speakerNames.removeAll()
                if self.state != .stopped { self.restartHere() }
            }
        })
        #if os(iOS)
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let began = type == AVAudioSession.InterruptionType.began.rawValue
            let ended = type == AVAudioSession.InterruptionType.ended.rawValue
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
            MainActor.assumeIsolated {
                guard let self else { return }
                if began {
                    let wasActive = self.state == .playing || self.state == .loading
                    if wasActive { self.pause() }
                    self.resumeAfterInterruption = wasActive
                } else if ended {
                    let resume = self.resumeAfterInterruption && shouldResume
                    self.resumeAfterInterruption = false
                    if resume, self.state == .paused { self.resume() }
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            // Headphones unplugged: stop talking out loud.
            guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated { self?.pause() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleMediaServicesReset() }
        })
        // 晃一下 while the timer fades out: 10 minutes more.
        observers.append(center.addObserver(forName: .yyShake, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.extendSleep() }
        })
        #endif
        // Kokoro ONNX weights (~168MB) are loaded lazily when the user actually plays with a Kokoro voice
        // instead of eagerly on every book open.
    }

    @ObservationIgnored private var ttsTrackedForRun = false

    // MARK: Controls

    /// Starts reading at `position`, or at the first sentence after it with something to read.
    /// `word`: in the narrator's voice, the first sentence starts at this moment of the recording
    /// (a word found by 搜索), not at its own start.
    func play(from position: Position, word: Double? = nil, paused: Bool = false) {
        #if os(iOS)
        resumeAfterInterruption = false
        #endif
        configChangeRestartTask?.cancel()
        configChangeRestartTask = nil
        failure = nil
        failedSpot = nil
        pausedAt = nil
        pausedAtSentenceEnd = false
        if case .until(let date, _) = sleep, date <= Date() { sleep = .off }
        let cachedCurrent = queued.first(where: { $0.extra == nil && $0.canReplay }) ?? lastPlayedLine
        let cachedNext = preRenderedNext
            ?? staged.first(where: { $0.extra == nil })
            ?? queued.dropFirst().first(where: { $0.extra == nil && $0.canReplay })
        let targetSpot = first(from: Spot(section: position.section, sentence: Int(position.sentence)))
        guard let start = targetSpot else {
            let hasAnySpeakable = first(from: Spot(section: detail.start, sentence: 0)) != nil
            stop()
            failureKind = .noSpeakableText
            failedWithSystemVoice = false
            failure = hasAnySpeakable
                ? String(localized: "当前位置之后没有可朗读的正文内容")
                : String(localized: "这本书没有可朗读的正文内容")
            return
        }

        // If the listener pressed Next while `start` is already mid-synthesis in `rendering`,
        // keep that in-flight synthesis task alive instead of cancelling and restarting from 0%.
        if word == nil, !paused, rendering != nil, renderingSpot == start,
           cachedNext?.spot != start, cachedCurrent?.spot != start {
            stopAudioOnly()
            lastPlayedLine = cachedCurrent
            ttsTrackedForRun = false
            startWord = nil
            if thermalState != .critical { thermalNotice = nil }
            spot = start
            nextToRender = start
            state = .loading
            claimRemote()
            loadArtwork()
            updateNowPlaying()
            onSentence?(start, 0, 0, false)
            return
        }

        reset()
        lastPlayedLine = cachedCurrent
        ttsTrackedForRun = false
        startWord = word.map { (Spot(section: position.section, sentence: Int(position.sentence)), $0) }
        if thermalState != .critical {
            thermalNotice = nil
        }
        spot = start
        nextToRender = start
        if paused {
            clearFadeIfNeeded()
            state = .paused
            claimRemote()
            loadArtwork()
            report()
            updateNowPlaying()
            return
        }
        state = .loading
        claimRemote()
        loadArtwork()
        updateNowPlaying()
        if word == nil, let cachedNext, cachedNext.spot == start {
            nextToRender = after(start)
            schedule(cachedNext)
        } else if word == nil, let cachedCurrent, cachedCurrent.spot == start {
            nextToRender = after(start)
            schedule(cachedCurrent)
            if let cachedNext, cachedNext.spot == nextToRender {
                nextToRender = after(cachedNext.spot)
                schedule(cachedNext)
            }
        } else {
            // Immediately move highlight, live subtitle, and page follow (< 16ms) while synthesizing.
            onSentence?(start, 0, 0, false)
        }
        render()
        if !narrated {
            let startLang = language(of: start.section)
            KokoroDownload.shared.startIfWifi(for: startLang)
        }
    }

    func pause() {
        #if os(iOS)
        resumeAfterInterruption = false
        #endif
        configChangeRestartTask?.cancel()
        configChangeRestartTask = nil
        guard state == .playing || state == .loading else { return }
        // 暂停即停预合成与云端预取，不继续在后台占算力、电量或额度。
        renderToken += 1
        rendering?.cancel()
        rendering = nil
        cancelFetchAhead()
        heard = heardNow()
        resumedAt = nil
        syncTask?.cancel()
        syncTask = nil
        pausedAt = Date()
        pausedAtSentenceEnd = false
        _node?.pause()
        state = .paused
        clearFadeIfNeeded()
        report()
        updateNowPlaying()
    }

    func resume() {
        #if os(iOS)
        resumeAfterInterruption = false
        #endif
        guard state == .paused else { return }
        let lastPause = pausedAt
        pausedAt = nil
        // In step-by-sentence mode, pressing Play after a sentence finished replays it from the start.
        if pausedAtSentenceEnd, let current = spot {
            play(from: current.position, paused: false)
            return
        }
        // Smart Rewind: after pausing ≥ 90s in continuous mode, gently reconnect with the narrative.
        // Disabled in step-by-sentence mode (Core Layer 0 rule).
        let smartRewindEnabled = UserDefaults.standard.object(forKey: "listen.smartRewind") as? Bool ?? true
        if let lastPause,
           let current = spot,
           playbackShouldSmartRewind(
               stepMode: stepMode,
               enabled: smartRewindEnabled,
               pausedSeconds: Date().timeIntervalSince(lastPause),
               thresholdSeconds: Self.smartRewindThreshold
           ) {
            let target = (started && heard >= 2.0) ? current : (before(current) ?? current)
            onSmartRewind?()
            play(from: target.position, paused: false)
            return
        }
        clearFadeIfNeeded()
        claimRemote()
        guard !queued.isEmpty || !staged.isEmpty else {
            state = .loading
            updateNowPlaying()
            return render()
        }
        guard startEngine() else { return }
        if queued.isEmpty { feedNode() }
        guard !queued.isEmpty else {
            state = .loading
            updateNowPlaying()
            return render()
        }
        _node?.play()
        if started {
            resumedAt = Date()
            state = .playing
            report()
            startSyncing()
        } else {
            began()
        }
        updateNowPlaying()
        render()
    }

    func stop() {
        #if os(iOS)
        resumeAfterInterruption = false
        #endif
        configChangeRestartTask?.cancel()
        configChangeRestartTask = nil
        let wasStopped = state == .stopped
        cancelFetchAhead()
        reset()
        lastPlayedLine = nil
        speakerNames.removeAll()
        voices.removeAll()
        readyOfflineVoice = nil
        thermalNotice = nil
        state = .stopped
        pausedAt = nil
        pausedAtSentenceEnd = false
        lastCompletedDurationMs = 0
        clearFadeIfNeeded()
        spot = nil
        _engine?.stop()
        #if os(iOS)
        if Self.remoteOwner === self {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
        updateNowPlaying()
        if !wasStopped { onStop?() }
    }

    /// The sentence being read or paused on, for the 播放条 under the shelf.
    var line: String? {
        guard let spot else { return nil }
        let all = sentences(spot.section)
        return all.indices.contains(spot.sentence) ? all[spot.sentence] : nil
    }

    /// Previous, current, and next sentences around the active spot (for Focus Listening View).
    func contextLines() -> (prev: String?, current: String?, next: String?) {
        guard let spot else { return (nil, nil, nil) }
        let cur = text(at: spot).trimmingCharacters(in: .whitespacesAndNewlines)
        let prev = before(spot).map { text(at: $0).trimmingCharacters(in: .whitespacesAndNewlines) }
        let next = after(spot).map { text(at: $0).trimmingCharacters(in: .whitespacesAndNewlines) }
        return (prev?.isEmpty == true ? nil : prev, cur.isEmpty ? nil : cur, next?.isEmpty == true ? nil : next)
    }

    /// Re-renders and replays the current sentence immediately (e.g. after a pronunciation rule fix).
    func replayCurrent() {
        textsChanged()
        guard let current = spot else { return }
        play(from: current.position, paused: state == .paused && !stepMode)
    }

    /// Replays the current sentence from its beginning immediately.
    func replayCurrentFromStart() {
        guard let current = spot else { return }
        play(from: current.position, paused: false)
    }

    /// Ends playback of the current sentence immediately and rests at `pausedAtSentenceEnd`
    /// with the highlight still on the current sentence (`→` shortcut in step mode).
    func finishCurrentSentence() {
        guard playbackControlAction(
            state: controlPlayState,
            stepMode: stepMode,
            input: .finishCurrent,
            headphoneMarksHeard: onMarkHeard != nil
        ) == .finishCurrent, let current = spot else { return }
        let durMs: Double = if let line = queued.first, line.extra == nil {
            (line.spokenSeconds ?? line.speech.seconds) / Double(max(rate, 0.5)) * 1000
        } else {
            max(1, lastCompletedDurationMs)
        }
        pauseAtEnd(of: current, durationMs: durMs)
    }

    /// Dispatches a logical playback control input using the shared Core Layer 0 rules.
    func handleControl(_ input: StepControlInput) {
        if fading {
            extendSleep()
            return
        }
        switch playbackControlAction(
            state: controlPlayState,
            stepMode: stepMode,
            input: input,
            headphoneMarksHeard: onMarkHeard != nil
        ) {
        case .noOp, .startFromScreen:
            break
        case .pauseMid:
            pause()
        case .resumeMid:
            resume()
        case .replayCurrent:
            replayCurrentFromStart()
        case .finishCurrent:
            finishCurrentSentence()
        case .nextAndPlay:
            skip(forward: true, forcePlay: true)
        case .nextStayPaused:
            skip(forward: true, forcePlay: false)
        case .previousAndPlay:
            skip(forward: false, forcePlay: true)
        case .previousStayPaused:
            skip(forward: false, forcePlay: false)
        case .markHeard:
            markHeard()
        }
    }
    /// How far into its section the voice is, 0–1.
    var sectionProgress: Double {
        guard let spot else { return 0 }
        let n = sentences(spot.section).count
        return n > 0 ? Double(spot.sentence + 1) / Double(n) : 0
    }

    /// Estimated total duration (seconds) of the current section at the current playback rate.
    var sectionDurationSeconds: Double {
        guard let spot else { return 0 }
        let totalChars = sectionCharPrefix(spot.section).last ?? 0
        let secIdx = Int(spot.section)
        let sectionUnits = detail.sections.indices.contains(secIdx) ? Double(detail.sections[secIdx].units) : 0
        let effectiveUnits = sectionUnits > 0 ? sectionUnits : Double(totalChars)
        guard effectiveUnits > 0 else { return 0 }
        return (effectiveUnits / 5.0) / max(0.5, Double(rate))
    }

    /// Estimated elapsed seconds within the current section (adjusted by playback rate) for the playback bar clock.
    func sectionElapsedSeconds(withinSentenceSec: Double = 0) -> Double {
        guard let spot else { return 0 }
        let prefix = sectionCharPrefix(spot.section)
        let totalChars = prefix.last ?? 0
        let idx = min(max(0, spot.sentence), max(0, prefix.count - 1))
        let beforeChars = idx < prefix.count ? prefix[idx] : 0
        let nextIdx = min(idx + 1, max(0, prefix.count - 1))
        let nextChars = nextIdx < prefix.count ? prefix[nextIdx] : beforeChars
        let lineChars = max(1, nextChars - beforeChars)
        let totalSec = sectionDurationSeconds
        guard totalSec > 0, totalChars > 0 else { return max(0, withinSentenceSec) }
        let baseSec = totalSec * (Double(beforeChars) / Double(totalChars))
        let lineSpanSec = totalSec * (Double(lineChars) / Double(totalChars))
        return min(totalSec, max(0, baseSec + min(max(0, withinSentenceSec), max(1, lineSpanSec))))
    }

    private func sectionCharPrefix(_ section: UInt32) -> [Int] {
        if let cached = sectionCharPrefixes[section] { return cached }
        let list = sentences(section)
        var arr: [Int] = []
        arr.reserveCapacity(list.count + 1)
        var acc = 0
        arr.append(0)
        for line in list {
            acc += line.count
            arr.append(acc)
        }
        sectionCharPrefixes[section] = arr
        return arr
    }

    /// 双击耳机: the sentence just heard is the one playing, or the one before when this one has
    /// only just begun. With nothing to highlight it in, moves on a sentence instead.
    func markHeard() {
        guard let spot, let onMarkHeard else { return skip(forward: true) }
        onMarkHeard(started && heardNow() < 1 ? before(spot) ?? spot : spot)
    }

    /// 跳过: past the recording's own talk being played, on to the next sentence.
    func skipExtra() {
        guard let line = queued.first, line.extra != nil else { return }
        let next = line.extra?.place == .head ? line.spot : after(line.spot)
        guard let next else { return stop() }
        onSkip?()
        play(from: next.position, paused: state == .paused)
    }

    /// 点这里听: the 片头 just passed, then on from the first sentence.
    func playHead() {
        guard let spot = spot ?? nextToRender, skippedHead != nil else { return }
        skippedHead = nil
        wantHead = true
        play(from: spot.position)
    }

    /// The 片头 offer is over.
    func dismissHead() { skippedHead = nil }

    /// Moves on, or back, by one sentence — from `origin` when given, else from `spot`.
    /// In step-by-sentence mode, jumping always starts speaking immediately even when paused.
    func skip(forward: Bool, from origin: Position? = nil, forcePlay: Bool? = nil) {
        let base: Spot?
        if let origin {
            base = Spot(section: origin.section, sentence: Int(origin.sentence))
        } else {
            base = spot
        }
        guard let base, var target = forward ? after(base) : before(base) else { return }
        // Past the sentences the recording doesn't read, or going back would land here again.
        if narrated, let guide {
            while guide.skips(target.section, target.sentence), let t = forward ? after(target) : before(target) { target = t }
        }
        onSkip?()
        let shouldPlay = forcePlay ?? (stepMode || state != .paused)
        play(from: target.position, paused: !shouldPlay)
    }

    /// Stops reading and lets go of the lock screen. The player can't be used afterwards.
    func close() {
        stop()
        teardownAudioGraph()
        releaseRemote()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    // MARK: The queue

    nonisolated enum Buffering: Int {
        case standard, system, kokoro, voiceCard

        init(voice: any Voice) {
            switch voice {
            case is CardVoice: self = .voiceCard
            case is KokoroVoice, is NeuTtsVoice, is NeuTtsClonedVoice: self = .kokoro
            case is SystemVoice: self = .system
            default: self = .standard
            }
        }

        func wantsMore(count: Int, seconds: @autoclosure () -> Double, thermal: ProcessInfo.ThermalState) -> Bool {
            if count <= 2 { return true }
            if thermal == .critical { return false }
            switch self {
            case .standard:
                return false
            case .system:
                return count <= 5
            case .kokoro:
                return count < 12 && seconds() < (thermal == .serious ? 8 : 20)
            case .voiceCard:
                return count < 40 && seconds() < (thermal == .serious ? 15 : 60)
            }
        }
    }

    private func cancelFetchAhead() {
        fetchingAhead?.task.cancel()
        fetchingAhead = nil
    }

    private func stopAudioOnly() {
        generation += 1
        extraPlaying = nil
        syncTask?.cancel()
        syncTask = nil
        _node?.stop()
        scheduledFrames = 0
        queued = []
        staged = []
        preRenderedNext = nil
        started = false
        heard = 0
        resumedAt = nil
        lastReportSpot = nil
        lastReportElapsedMs = 0
        lastReportAt = nil
        lastReportPlaying = false
    }

    private func reset() {
        configChangeRestartTask?.cancel()
        configChangeRestartTask = nil
        generation += 1
        renderToken += 1
        extraPlaying = nil
        rendering?.cancel()
        rendering = nil
        renderingSpot = nil
        cancelFetchAhead()
        syncTask?.cancel()
        syncTask = nil
        _node?.stop()
        scheduledFrames = 0
        queued = []
        staged = []
        preRenderedNext = nil
        buffering = .standard
        started = false
        nextToRender = nil
        heard = 0
        resumedAt = nil
        lastReportSpot = nil
        lastReportElapsedMs = 0
        lastReportAt = nil
        lastReportPlaying = false
    }

    /// Drops pre-rendered sentences not yet committed to the audio node and cancels in-flight synthesis,
    /// without interrupting the sentence currently playing.
    private func dropStaged() {
        renderToken += 1
        rendering?.cancel()
        rendering = nil
        renderingSpot = nil
        cancelFetchAhead()
        staged = []
        preRenderedNext = nil
        if let last = queued.last {
            nextToRender = last.extra?.place == .head ? last.spot : after(last.spot)
        } else {
            nextToRender = spot
        }
    }

    /// Committed audio may finish, but replay must use the new voice, roles and text.
    private func invalidateRenderedSpeech() {
        for i in queued.indices { queued[i].canReplay = false }
        lastPlayedLine = nil
        dropStaged()
    }

    /// Keeps an already-rendered N+1 sentence when toggling step-by-sentence mode on, discarding anything beyond it.
    private func pruneStagedForStepMode() {
        let immediateNext: Spot? = if let last = queued.last {
            last.extra?.place == .head ? last.spot : after(last.spot)
        } else {
            spot
        }
        if let want = immediateNext, let keep = staged.first(where: { $0.extra == nil && $0.spot == want }) {
            renderToken += 1
            rendering?.cancel()
            rendering = nil
            renderingSpot = nil
            cancelFetchAhead()
            staged = [keep]
            preRenderedNext = keep
            nextToRender = after(want)
        } else if rendering != nil, renderingSpot == immediateNext {
            cancelFetchAhead()
            staged = []
        } else {
            dropStaged()
        }
    }

    /// 当前队列剩余可听秒数（按当前倍速折算）。
    private func queuedAheadSeconds() -> Double {
        guard let first = queued.first else {
            return staged.reduce(0.0) { $0 + $1.speech.seconds } / Double(max(rate, 0.5))
        }
        let firstLeft = max(0, first.speech.seconds - heardNow())
        let rest = queued.dropFirst().reduce(0.0) { $0 + $1.speech.seconds }
            + staged.reduce(0.0) { $0 + $1.speech.seconds }
        return (firstLeft + rest) / Double(max(rate, 0.5))
    }

    private func wantsMoreBuffered() -> Bool {
        guard state != .paused, state != .stopped else { return false }
        if stepMode {
            // Keep only the current sentence + 1 pre-rendered next sentence warm so Next plays
            // immediately without wasting synthesis/cloud tokens while paused between sentences.
            return queued.count + staged.count < 2
        }
        let policy = narrated ? Buffering.standard : buffering
        return policy.wantsMore(count: queued.count + staged.count, seconds: queuedAheadSeconds(), thermal: thermalState)
    }

    private func thermalChanged() {
        thermalState = ProcessInfo.processInfo.thermalState
        if thermalState == .critical, state == .playing || state == .loading {
            thermalNotice = String(localized: "设备温度偏高，已放缓后台语音准备；可稍作暂停或切换其他声音")
        } else if thermalState != .critical {
            thermalNotice = nil
        }
    }

    private func liveVoiceBecameReady() {
        // 正在听或暂停时不自动切声：停下状态仅清缓存供下次新开朗读使用；
        // 播放/暂停中则提示刚下好的离线默认旁白，由用户主动确认后再切换。
        if state == .stopped {
            readyOfflineVoice = nil
            voices.removeAll()
            return
        }
        guard !narrated else { return }
        let lang = language
        guard !hasSavedVoice(for: lang) else { return }
        let key = Self.cacheKey(for: lang)
        let current = voices[key].flatMap { $0 } ?? voices[lang].flatMap { $0 }
        if current is NeuTtsVoice || current is NeuTtsClonedVoice || current is KokoroVoice || current is CardVoice { return }
        let candidate: (any Voice)? = NeuTtsModel.defaultNarrator(for: lang)
            ?? (KokoroModel.isInstalled ? KokoroModel.defaultNarrator(for: lang) : nil)
        if let candidate {
            readyOfflineVoice = candidate
        }
    }

    /// 用户暂不切换，收起就绪提示并继续使用当前声音。
    func dismissReadyOfflineVoice() {
        readyOfflineVoice = nil
    }

    /// Renders sentences until enough are queued.
    private func render() {
        guard rendering == nil, state != .paused, state != .stopped else { return }
        let token = renderToken
        rendering = Task(priority: .userInitiated) { [weak self] in
            while let self, self.renderToken == token, let spot = self.nextToRender {
                guard self.wantsMoreBuffered() else { break }
                // Debounce background lookahead slightly when local ONNX voices are active so rapid
                // ↑/↓/click stepping never contends on the serial ONNX session.
                if !self.queued.isEmpty, !self.narrated,
                   self.buffering == .kokoro || self.buffering == .voiceCard {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled, self.renderToken == token, self.wantsMoreBuffered(), self.nextToRender == spot else { break }
                }
                self.renderingSpot = spot
                defer {
                    if self.renderToken == token, self.renderingSpot == spot {
                        self.renderingSpot = nil
                    }
                }
                let language = self.language(of: spot.section)
                if self.thermalState == .critical {
                    if self.thermalNotice == nil {
                        self.thermalNotice = String(localized: "设备温度偏高，已放缓后台语音准备；可稍作暂停或切换其他声音")
                    }
                } else if self.thermalNotice != nil {
                    self.thermalNotice = nil
                }
                var speech: Speech?
                if self.narrated, let recording = self.recording {
                    // Not in the recording, and not to be read by the voice: on to the next.
                    if let guide = self.guide, guide.skips(spot.section, spot.sentence) {
                        self.nextToRender = self.after(spot)
                        continue
                    }
                    // 片头: before the recording's first sentence, played when it isn't skipped
                    // (or asked for), else offered on the capsule.
                    if let guide = self.guide, let head = guide.head, guide.isFirst(spot.section, spot.sentence), self.queued.isEmpty, self.staged.isEmpty {
                        if self.wantHead || !guide.settings.headTail {
                            self.wantHead = false
                            if let clip = await Self.clip(recording, head.t0, head.t1) {
                                guard self.renderToken == token else { return }
                                self.schedule(Line(spot: spot, speech: clip, extra: head))
                            }
                        } else {
                            self.skippedHead = head
                        }
                    }
                    let word = self.startWord.flatMap { $0.0 == spot ? $0.1 : nil }
                    self.startWord = nil
                    speech = await Self.narrate(recording, spot, from: word)
                }
                // Multi-voice & real-time same-gender VC pipeline (works with ANY Yuyue voice).
                var castHandled = false
                if speech == nil, !self.narrated,
                   self.script.voice == nil,
                   let dataDir = LiveVoiceModel.context?.dataDir ?? Audiobooks.shared?.dataDir {
                    let defaultNarrator = (try? self.resolveVoiceForPlayback(for: language))?.id
                        ?? Self.savedVoiceID(for: language)
                        ?? ""
                    do {
                        if let castResult = try await CastScriptWorker.renderSentence(
                            core: self.core,
                            dataDir: dataDir,
                            bookID: self.detail.summary.id,
                            section: spot.section,
                            sentence: spot.sentence,
                            language: language,
                            defaultNarratorID: defaultNarrator
                        ) {
                            castHandled = true
                            self.buffering = .standard
                            speech = castResult.speech
                            if let rn = castResult.roleName {
                                self.speakerNames[spot] = rn
                            } else {
                                self.speakerNames.removeValue(forKey: spot)
                            }
                            if !self.stepMode {
                                CastScriptWorker.shared.prefetchAhead(
                                    core: self.core,
                                    dataDir: dataDir,
                                    bookID: self.detail.summary.id,
                                    section: spot.section,
                                    fromSentence: spot.sentence,
                                    language: language,
                                    defaultNarratorID: defaultNarrator
                                )
                            }
                            if speech != nil, !self.ttsTrackedForRun {
                                self.ttsTrackedForRun = true
                                AirTraffic.trackTtsStarted(
                                    engine: AirTraffic.ttsEngine(forVoiceID: defaultNarrator),
                                    surface: "reader"
                                )
                            }
                        }
                    } catch {
                        if error is CancellationError || Task.isCancelled || self.renderToken != token { return }
                        self.failed(Self.failureMessage(for: error))
                        return
                    }
                }
                if speech == nil, !castHandled {
                    let customScriptVoice = self.script.voice?(spot.section, spot.sentence, language)
                    let chosenVoice: (any Voice)?
                    do {
                        chosenVoice = try customScriptVoice ?? self.resolveVoiceForPlayback(for: language)
                    } catch {
                        if error is CancellationError || Task.isCancelled || self.renderToken != token { return }
                        self.failed(Self.failureMessage(for: error))
                        return
                    }
                    guard let voice = chosenVoice else {
                        let name = Locale.current.localizedString(forLanguageCode: language) ?? language
                        #if os(macOS)
                        self.failed(String(localized: "当前设备尚未安装\(name)系统语音，可在「系统设置 › 辅助功能 › 朗读内容」中下载。"), kind: .missingSystemVoice)
                        #else
                        self.failed(String(localized: "当前设备尚未安装\(name)系统语音，可在「设置 › 辅助功能 › 朗读内容」中下载。"), kind: .missingSystemVoice)
                        #endif
                        return
                    }
                    self.buffering = Buffering(voice: voice)
                    if !self.stepMode, let cloud = voice as? CloudVoice { self.fetchAhead(cloud, from: spot, language: language) }
                    do {
                        speech = try await voice.render(self.text(at: spot), language: language)
                        if !self.ttsTrackedForRun {
                            self.ttsTrackedForRun = true
                            AirTraffic.trackTtsStarted(
                                engine: AirTraffic.ttsEngine(for: voice),
                                surface: "reader"
                            )
                        }
                    } catch {
                        if error is CancellationError || Task.isCancelled || self.renderToken != token { return }
                        self.failed(Self.failureMessage(for: error), kind: .voice, usingSystemVoice: voice is SystemVoice)
                        return
                    }
                    speech = speech?.trimmingExcessTrailingSilence()
                }
                guard self.renderToken == token else { return }
                self.nextToRender = self.after(spot)
                // A sentence with nothing to say (a lone dash, say) is skipped.
                if let speech { self.schedule(Line(spot: spot, speech: speech)) }
                // The recording's own talk after it, when it's played.
                if self.narrated, let recording = self.recording, let e = self.guide?.extra(after: spot.section, spot.sentence),
                   let clip = await Self.clip(recording, e.t0, e.t1) {
                    guard self.renderToken == token else { return }
                    self.schedule(Line(spot: spot, speech: clip, extra: e))
                }
            }
            guard let self, self.renderToken == token else { return }
            self.rendering = nil
            self.renderingSpot = nil
            // The book is over once the last sentence has played.
            if self.queued.isEmpty && self.staged.isEmpty && self.nextToRender == nil && self.state == .loading { self.stop() }
        }
    }

    /// 滑动窗口预取: a cloud voice fetches only the next few sentences ahead of playback,
    /// avoiding paying for the entire chapter if the listener stops or switches voices early.
    private func fetchAhead(_ voice: CloudVoice, from spot: Spot, language: String) {
        if let cur = fetchingAhead, cur.section == spot.section, cur.voice == voice.id,
           spot.sentence <= cur.sentence + 1 {
            return
        }
        fetchingAhead?.task.cancel()
        let all = sentences(spot.section)
        let start = spot.sentence + 1
        guard start < all.count else { fetchingAhead = nil; return }
        let end = min(all.count, start + Self.cloudPrefetchWindow)
        let texts = Array(all[start ..< end])
        fetchingAhead = (spot.section, spot.sentence, voice.id, Task(priority: .utility) { await voice.prefetch(texts, language: language) })
    }

    @concurrent nonisolated private static func narrate(_ recording: Recording, _ spot: Spot, from: Double? = nil) async -> Speech? {
        recording.speech(section: spot.section, sentence: spot.sentence, from: from)
    }

    /// 试听 a stretch of the recording, without moving the book.
    func preview(from start: Double, to end: Double) {
        guard let recording else { return }
        if state == .playing || state == .loading { pause() }
        let token = Self.previewing.beginClaim()
        Task {
            guard let speech = await Self.clip(recording, start, end) else { return }
            Self.previewing.play(speech, ifCurrent: token)
        }
    }

    @concurrent nonisolated private static func clip(_ recording: Recording, _ start: Double, _ end: Double) async -> Speech? {
        recording.clip(from: start, to: end)
    }

    private static let previewing = ClipPlayer()

    private func schedule(_ line: Line) {
        if queued.isEmpty, case .until(let date, _) = sleep, Date() >= date {
            fallAsleep(at: line.spot)
            return
        }
        if stepMode, !narrated, line.extra == nil {
            if state == .paused && pausedAtSentenceEnd {
                preRenderedNext = line
                return
            }
            if !queued.isEmpty {
                // Next can be pressed before the playing sentence reaches its end.
                preRenderedNext = line
            }
        }
        staged.append(line)
        let wasEmpty = queued.isEmpty
        if wasEmpty, state == .loading || state == .playing {
            guard startEngine() else { return }
        }
        feedNode()
        guard wasEmpty, !queued.isEmpty, state == .loading || state == .playing else { return }
        _node?.play()
        began()
    }

    private func feedNode() {
        let generation = generation
        let maxOnNode = stepMode ? 1 : Self.nodeAhead
        guard queued.count < maxOnNode, !staged.isEmpty else { return }
        let node = ensureAudioGraph().node
        while queued.count < maxOnNode, !staged.isEmpty {
            var line = staged.removeFirst()
            line.startFrame = scheduledFrames
            scheduledFrames += Int64(line.speech.buffer.frameLength)
            node.scheduleBuffer(line.speech.buffer, completionCallbackType: .dataPlayedBack,
                                completionHandler: Self.onMain { [weak self] in self?.played(generation) })
            queued.append(line)
        }
    }

    private func played(_ generation: Int) {
        guard generation == self.generation, !queued.isEmpty else { return }
        let doneLine = queued[0]
        let done = doneLine.spot
        onSentenceCompleted?(done)
        let finishedMs = (doneLine.spokenSeconds ?? doneLine.speech.seconds) / Double(max(rate, 0.5)) * 1000
        let next = queued.count > 1 ? queued[1].spot : (staged.first?.spot ?? nextToRender)
        switch Self.nextActionAfterPlayed(done: done, next: next, sleep: sleep, stepMode: stepMode) {
        case .sleepAt(let target):
            return fallAsleep(at: target)
        case .pauseAtDone(let target):
            return pauseAtEnd(of: target, durationMs: finishedMs)
        case .advance:
            break
        }
        queued.removeFirst()
        let wasEmpty = queued.isEmpty
        if wasEmpty, !staged.isEmpty, state == .loading || state == .playing {
            guard startEngine() else { return }
        }
        feedNode()
        started = false
        if !queued.isEmpty {
            if wasEmpty, state == .loading || state == .playing {
                _node?.play()
            }
            // The node is already playing the next one.
            began()
        } else if nextToRender == nil && rendering == nil {
            // Read to the very end, not stopped by hand or by the timer.
            let finish = onFinish
            stop()
            finish?()
            return
        } else {
            // Rendering fell behind; the next sentence starts as soon as it's ready.
            state = .loading
        }
        render()
    }

    nonisolated static func shouldSleep(after done: Spot, next: Spot?, sleep: Sleep, now: Date = Date()) -> Bool {
        switch sleep {
        case .off: false
        case .sentence: true
        case .chapter: next == nil || next?.section != done.section
        case .until(let date, _): now >= date
        }
    }

    nonisolated static func nextActionAfterPlayed(
        done: Spot,
        next: Spot?,
        sleep: Sleep,
        stepMode: Bool = false,
        now: Date = Date()
    ) -> PlayedAction {
        let outcome = playbackAfterSentenceEnd(
            stepMode: stepMode,
            sleepTriggered: shouldSleep(after: done, next: next, sleep: sleep, now: now),
            loopEnabled: false,
            loopWraps: false
        )
        return switch outcome {
        case .sleepAtLoop, .sleepAtDone: .sleepAt(done)
        case .sleepAtNext: .sleepAt(next ?? done)
        case .pauseAtDone: .pauseAtDone(done)
        case .loopBack, .advance: .advance
        }
    }

    /// Pauses in place at the end of a completed sentence (step-by-sentence mode):
    /// cursor and full ink highlight stay on `done`, while any already-rendered next sentence is kept warm.
    private func pauseAtEnd(of done: Spot, durationMs: Double) {
        let completedCurrent = queued.first(where: { $0.extra == nil && $0.spot == done && $0.canReplay }) ?? lastPlayedLine
        let cachedNext = staged.first(where: { $0.extra == nil })
        if cachedNext == nil, rendering != nil {
            // Short sentence ended while N+1 is still synthesizing: let N+1 finish into `preRenderedNext`.
            stopAudioOnly()
        } else {
            reset()
            preRenderedNext = cachedNext
        }
        lastPlayedLine = completedCurrent
        spot = done
        nextToRender = done
        pausedAtSentenceEnd = true
        lastCompletedDurationMs = max(1, durationMs)
        pausedAt = Date()
        state = .paused
        clearFadeIfNeeded()
        report()
        updateNowPlaying()
    }

    private func clearFadeIfNeeded() {
        if case .until(let date, _) = sleep, date <= Date() {
            sleep = .off
        } else if fading || (_engine?.mainMixerNode.outputVolume ?? 1) < 1 {
            fading = false
            _engine?.mainMixerNode.outputVolume = 1
        }
    }

    private func sleepChanged(from old: Sleep) {
        if old == .off { sleepFrom = spot }
        fadeTask?.cancel()
        fading = false
        _engine?.mainMixerNode.outputVolume = 1
        guard case .until(let date, _) = sleep else { return }
        fadeTask = Task { [weak self] in
            let lead = date.timeIntervalSinceNow - Self.fadeSeconds
            if lead > 0 { try? await Task.sleep(for: .seconds(lead)) }
            while !Task.isCancelled, let self, case .until(let d, _) = self.sleep {
                let left = d.timeIntervalSinceNow
                guard self.state == .playing || self.state == .loading else {
                    // Paused: nothing fades, and no key is taken for 续 10 分钟; the time passing
                    // meanwhile ends the timer, so playing again doesn't stop a moment later.
                    if left <= 0 { self.sleep = .off; return }
                    if self.fading || (self._engine?.mainMixerNode.outputVolume ?? 1) < 1 {
                        self.fading = false
                        self._engine?.mainMixerNode.outputVolume = 1
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                    continue
                }
                if left <= 0 {
                    if self.state == .loading {
                        if let at = self.spot ?? self.nextToRender {
                            self.fallAsleep(at: at)
                        } else {
                            self.sleep = .off
                        }
                        return
                    }
                    if !self.fading { self.fading = true }
                    self._engine?.mainMixerNode.outputVolume = 0
                    try? await Task.sleep(for: .milliseconds(200))
                    continue
                }
                if !self.fading { self.fading = true }
                self._engine?.mainMixerNode.outputVolume = Float(max(0, min(1, left / Self.fadeSeconds)))
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    static let fadeSeconds: Double = 20

    /// 续 10 分钟: while the timer fades out.
    func extendSleep() {
        guard fading, case .until(_, let m) = sleep else { return }
        sleep = .until(Date().addingTimeInterval(600), minutes: m)
    }

    /// Extends an active timed sleep countdown by `minutes` (e.g. from the unified 定时 panel).
    func extendSleep(byMinutes minutes: Int) {
        guard minutes > 0, case .until(let date, _) = sleep else { return }
        let base = max(Date(), date)
        let nextDate = base.addingTimeInterval(Double(minutes) * 60)
        let totalMinutes = max(1, Int((nextDate.timeIntervalSinceNow / 60).rounded(.up)))
        sleep = .until(nextDate, minutes: totalMinutes)
    }

    /// Stops between sentences for the sleep timer, paused where it would have gone on.
    private func fallAsleep(at spot: Spot) {
        reset()
        let from = sleepFrom
        sleep = .off
        sleepFrom = from
        self.spot = spot
        nextToRender = spot
        state = .paused
        report()
        updateNowPlaying()
        onSleep?(spot)
    }

    private func began() {
        guard let line = queued.first else { return }
        let resumedPlayback = state != .playing
        let newSection = spot?.section != line.spot.section
        if extraPlaying != line.extra { extraPlaying = line.extra }
        if line.extra == nil, skippedHead != nil, spot != nil, spot != line.spot { skippedHead = nil }
        spot = line.spot
        if newSection {
            if thermalState != .critical {
                thermalNotice = nil
            }
        }
        started = true
        heard = 0
        resumedAt = Date()
        state = .playing
        report()
        startSyncing()
        if newSection || resumedPlayback { updateNowPlaying() }
    }

    private func failed(_ message: String, kind: FailureKind = .voice, usingSystemVoice: Bool = false) {
        let resumeSpot = spot ?? nextToRender
        stop()
        failedSpot = resumeSpot
        failureKind = kind
        failedWithSystemVoice = usingSystemVoice
        failure = message
    }

    private func hardwareHeardSeconds(for line: Line) -> Double? {
        guard let engine = _engine, let node = _node, engine.isRunning,
              let renderTime = node.lastRenderTime,
              renderTime.isSampleTimeValid,
              let playerTime = node.playerTime(forNodeTime: renderTime),
              playerTime.sampleRate > 0,
              playerTime.sampleTime >= 0 else { return nil }
        let frames = max(0, playerTime.sampleTime - line.startFrame)
        return Double(frames) / playerTime.sampleRate
    }

    private func heardNow() -> Double {
        if state == .playing, started, let line = queued.first, let hw = hardwareHeardSeconds(for: line) {
            return hw
        }
        return heard + (resumedAt.map { Date().timeIntervalSince($0) * Double(rate) } ?? 0)
    }

    private func startSyncing() {
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(55))
                guard !Task.isCancelled, let self else { return }
                guard self.state == .playing, self.started, let line = self.queued.first, line.extra == nil else { continue }
                let effRate = Double(max(0.5, self.rate))
                let durationMs = (line.spokenSeconds ?? line.speech.seconds) / effRate * 1000
                let actualMs = min(durationMs, max(0, self.heardNow() / effRate * 1000))
                let predictedMs: Double = if self.lastReportSpot == line.spot, self.lastReportPlaying, let at = self.lastReportAt {
                    min(durationMs, self.lastReportElapsedMs + Date().timeIntervalSince(at) * 1000)
                } else {
                    -1_000
                }
                if abs(actualMs - predictedMs) >= 45 {
                    self.report()
                }
            }
        }
    }

    /// 听读书: the moment of the recording being heard now (whole-recording seconds), or nil
    /// when the narrator isn't reading.
    func recordingNow() -> Double? {
        guard narrated, let line = queued.first, line.extra == nil,
              let start = recording?.start(section: line.spot.section, sentence: line.spot.sentence) else { return nil }
        return start + min(line.speech.seconds, max(0, heardNow()))
     }

    private func report() {
        if started, let line = queued.first {
            guard line.extra == nil else { return }
            let effRate = Double(max(0.5, rate))
            let duration = line.spokenSeconds ?? line.speech.seconds
            let elapsed = min(duration, max(0, heardNow()))
            let durMs = duration / effRate * 1000
            let elapsedMs = elapsed / effRate * 1000
            let moving = state == .playing
            lastReportSpot = line.spot
            lastReportElapsedMs = elapsedMs
            lastReportAt = Date()
            lastReportPlaying = moving
            onSentence?(line.spot, durMs, elapsedMs, moving)
        } else if state == .paused, let spot, extraPlaying == nil {
            lastReportSpot = spot
            lastReportAt = Date()
            lastReportPlaying = false
            if pausedAtSentenceEnd {
                let dur = max(1, lastCompletedDurationMs)
                lastReportElapsedMs = dur
                onSentence?(spot, dur, dur, false)
            } else {
                lastReportElapsedMs = 0
                onSentence?(spot, 0, 0, false)
            }
        }
    }

    private func rateChanged(from old: Float) {
        // What was heard so far was heard at the old speed.
        if let resumedAt {
            heard += Date().timeIntervalSince(resumedAt) * Double(old)
            self.resumedAt = Date()
        }
        _speed?.rate = min(3, max(0.5, rate))
        report()
        updateNowPlaying()
        render()
    }

    /// 分角色: who says a line changed. Committed sentences on the audio node finish;
    /// later ones are read by whoever says them now without cutting off or jumping the page.
    func speakersChanged() {
        speakerNames.removeAll()
        invalidateRenderedSpeech()
        render()
    }

    /// 分角色: committed sentences on the audio node finish with their current voice; later ones use the new role.
    func rolesChanged() {
        speakerNames.removeAll()
        invalidateRenderedSpeech()
        render()
    }

    func speakerName(for spot: Spot) -> String? {
        speakerNames[spot]
    }

    private func restartHere() {
        preRenderedNext = nil
        guard let spot, state != .stopped else { return }
        play(from: spot.position, paused: state == .paused)
    }

    private func startEngine() -> Bool {
        #if os(iOS)
        onStartPlayback?()
        do {
            try AudioMixPrefs.activatePlaybackSession()
        } catch {
            let ns = error as NSError
            let route = AVAudioSession.sharedInstance().currentRoute.outputs.map { "\($0.portType.rawValue):\($0.portName)" }.joined(separator: ",")
            Self.logger.error("activatePlaybackSession failed domain=\(ns.domain, privacy: .public) code=\(ns.code) mix=\(AudioMixPrefs.mixWithOthers) route=\(route, privacy: .public) desc=\(ns.localizedDescription, privacy: .public)")
            failed(String(localized: "音频播放受阻，请检查音量或播放设备后重试"), kind: .audioOutput)
            return false
        }
        #endif
        let engine = ensureAudioGraph().engine
        if engine.isRunning { return true }
        do {
            engine.prepare()
            try engine.start()
            return true
        } catch {
            let first = error as NSError
            Self.logger.warning("AVAudioEngine start failed once; rebuilding graph domain=\(first.domain, privacy: .public) code=\(first.code) desc=\(first.localizedDescription, privacy: .public)")
            teardownAudioGraph()
            requeueQueuedIntoStaged()
            #if os(iOS)
            do {
                try AudioMixPrefs.activatePlaybackSession()
            } catch {
                let ns = error as NSError
                Self.logger.error("activatePlaybackSession retry failed domain=\(ns.domain, privacy: .public) code=\(ns.code) desc=\(ns.localizedDescription, privacy: .public)")
                failed(String(localized: "音频播放受阻，请检查音量或播放设备后重试"), kind: .audioOutput)
                return false
            }
            #endif
            let fresh = ensureAudioGraph().engine
            do {
                fresh.prepare()
                try fresh.start()
                return true
            } catch {
                let second = error as NSError
                Self.logger.error("AVAudioEngine rebuild start failed domain=\(second.domain, privacy: .public) code=\(second.code) desc=\(second.localizedDescription, privacy: .public)")
                teardownAudioGraph()
                failed(String(localized: "音频播放受阻，请检查音量或播放设备后重试"), kind: .audioOutput)
                return false
            }
        }
    }

    // MARK: The book's sentences

    /// The words changed (替换规则): sentences not yet rendered are read anew.
    func textsChanged() {
        texts = [:]
        sectionCharPrefixes = [:]
        invalidateRenderedSpeech()
        render()
    }

    private func sentences(_ section: UInt32) -> [String] {
        if let cached = texts[section] { return cached }
        let loaded = script.sentences(section)
        texts[section] = loaded
        return loaded
    }

    private func text(at spot: Spot) -> String {
        let all = sentences(spot.section)
        return all.indices.contains(spot.sentence) ? all[spot.sentence] : ""
    }

    private func language(of section: UInt32) -> String {
        script.language(section)
    }

    // MARK: Voices

    nonisolated static let voicePreferenceChanged = Notification.Name("yuyue.voicePreferenceChanged")

    nonisolated static func voiceKey(_ language: String) -> String { "player.voice." + language }

    /// The language of the section being read, or of the book.
    var language: String {
        (spot ?? failedSpot).map { language(of: $0.section) } ?? detail.summary.language
    }

    nonisolated static func canonicalLanguage(_ language: String) -> String {
        let t = language.replacingOccurrences(of: "_", with: "-").trimmingCharacters(in: .whitespaces).lowercased()
        if t == "yue" || t.hasPrefix("zh-hk") || t.hasPrefix("zh-mo") { return "yue" }
        if t == "zh" || t.hasPrefix("zh-") || t == "cmn" || t.hasPrefix("cmn-") { return "zh" }
        if t == "en" || t.hasPrefix("en-") { return "en" }
        let base = t.split(separator: "-").first.map(String.init) ?? t
        return base.isEmpty ? language : base
    }

    nonisolated static func savedVoiceID(for language: String, defaults: UserDefaults = .standard) -> String? {
        let key = canonicalLanguage(language)
        if let canon = defaults.string(forKey: voiceKey(key)), !canon.isEmpty { return canon }
        return nil
    }

    /// Saves or clears the narrator voice preference under the canonical language key so Settings
    /// and Reader stay aligned.
    nonisolated static func saveVoicePreference(
        _ voiceID: String?,
        for language: String,
        notify: Bool = true,
        defaults: UserDefaults = .standard
    ) {
        let key = voiceKey(canonicalLanguage(language))
        let trimmed = voiceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            defaults.set(trimmed, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
        if notify {
            NotificationCenter.default.post(name: voicePreferenceChanged, object: nil)
        }
    }

    /// Whether the user has explicitly saved a voice override for `language`.
    func hasSavedVoice(for language: String) -> Bool {
        Self.savedVoiceID(for: language) != nil
    }

    /// The voice reading `language` now.
    func currentVoice(for language: String) -> (any Voice)? {
        voice(for: language, section: spot?.section)
    }

    private static func cacheKey(for language: String) -> String {
        canonicalLanguage(language)
    }

    private static func failureMessage(for error: Error) -> String {
        if let saved = error as? SavedVoiceError, let desc = saved.errorDescription {
            return desc
        }
        return Library.userMessage(for: error, fallback: String(localized: "朗读暂时中断，请重试或切换其他声音"))
    }

    private enum SavedVoiceError: LocalizedError {
        case unavailable

        var errorDescription: String? {
            String(localized: "当前所选声音暂不可用或不支持本章语言，请重新选择声音")
        }
    }

    /// Reads `language` with another voice from now on, starting the sentence again in it.
    func choose(_ voice: any Voice, for language: String) {
        let key = Self.cacheKey(for: language)
        Self.saveVoicePreference(voice.id, for: language, notify: false)
        readyOfflineVoice = nil
        invalidateRenderedSpeech()
        voices[key] = voice
        speakerNames.removeAll()
        restartHere()
    }

    /// The current voice failed: switch to a system voice on this device and continue from where it stopped.
    func useSystemVoice() {
        let lang = language
        let key = Self.cacheKey(for: lang)
        let resumeAt = failedSpot ?? spot
        failure = nil
        if let sys = SystemVoice.best(for: lang) {
            invalidateRenderedSpeech()
            Self.saveVoicePreference(sys.id, for: lang, notify: false)
            voices[key] = sys
            speakerNames.removeAll()
            if let resumeAt {
                play(from: resumeAt.position)
            } else {
                restartHere()
            }
        } else {
            let name = Locale.current.localizedString(forLanguageCode: lang) ?? lang
            #if os(macOS)
            failed(String(localized: "当前设备尚未安装\(name)系统语音，可在「系统设置 › 辅助功能 › 朗读内容」中下载。"), kind: .missingSystemVoice)
            #else
            failed(String(localized: "当前设备尚未安装\(name)系统语音，可在「设置 › 辅助功能 › 朗读内容」中下载。"), kind: .missingSystemVoice)
            #endif
        }
    }

    /// Retries reading from the sentence where playback failed.
    func retry() {
        guard let resumeAt = failedSpot ?? spot else {
            failure = nil
            return
        }
        failure = nil
        play(from: resumeAt.position)
    }

    /// 试听: a few words in `voice`, without moving the book.
    func preview(_ voice: any Voice, text: String) {
        if state == .playing || state == .loading { pause() }
        // A 试听 that doesn't come out isn't reading stopping: the picker says so in its own
        // footer (PreviewState.failedID), not the window's 朗读停下了 card.
        Voices.preview(voice, text: text)
    }

    private func resolveVoiceForPlayback(for language: String) throws -> (any Voice)? {
        let key = Self.cacheKey(for: language)
        if let known = voices[key] { return known }
        if let savedID = Self.savedVoiceID(for: language) {
            // 任何涉及回退或自动切换声音的地方都需要经过确认（见 docs/dev/multi-platform-architecture.md）。
            guard let chosen = Voices.find(savedID, bookID: detail.summary.id), chosen.speaks(language) else {
                throw SavedVoiceError.unavailable
            }
            voices[key] = chosen
            return chosen
        }
        return voice(for: language)
    }

    private func voice(for language: String, section: UInt32? = nil) -> (any Voice)? {
        let key = Self.cacheKey(for: language)
        if let known = voices[key] { return known }
        if let savedID = Self.savedVoiceID(for: language), let chosen = Voices.find(savedID, bookID: detail.summary.id) {
            voices[key] = chosen
            return chosen
        }
        if let def = NeuTtsModel.defaultNarrator(for: language) {
            voices[key] = def
            return def
        }
        if KokoroModel.isInstalled, let def = KokoroModel.defaultNarrator(for: language) {
            voices[key] = def
            return def
        }
        if CloudVoice.Provider.free.isSetUp, CardVoice.supportsLanguage(language),
           let free = CloudVoice.all().first(where: { $0.provider == .free && $0.speaks(language) }) {
            voices[key] = free
            return free
        }
        let sys = SystemVoice.best(for: language)
        voices[key] = sys
        return sys
    }

    private static func isSpeakable(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// `spot` itself when it can be read, or the first speakable sentence after it.
    private func first(from spot: Spot) -> Spot? {
        let list = sentences(spot.section)
        var i = max(0, spot.sentence)
        while i < list.count {
            if Self.isSpeakable(list[i]) {
                return Spot(section: spot.section, sentence: i)
            }
            i += 1
        }
        return firstSentence(after: spot.section)
    }

    private func after(_ spot: Spot) -> Spot? {
        let list = sentences(spot.section)
        var i = max(0, spot.sentence + 1)
        while i < list.count {
            if Self.isSpeakable(list[i]) {
                return Spot(section: spot.section, sentence: i)
            }
            i += 1
        }
        return firstSentence(after: spot.section)
    }

    private func before(_ spot: Spot) -> Spot? {
        let current = sentences(spot.section)
        var i = min(spot.sentence - 1, current.count - 1)
        while i >= 0 {
            if Self.isSpeakable(current[i]) {
                return Spot(section: spot.section, sentence: i)
            }
            i -= 1
        }
        var section = spot.section
        while let previous = script.previous(section) {
            let list = sentences(previous)
            var j = list.count - 1
            while j >= 0 {
                if Self.isSpeakable(list[j]) {
                    return Spot(section: previous, sentence: j)
                }
                j -= 1
            }
            section = previous
        }
        return nil
    }

    private func firstSentence(after section: UInt32) -> Spot? {
        var section = section
        while let next = script.next(section) {
            let list = sentences(next)
            for i in list.indices where Self.isSpeakable(list[i]) {
                return Spot(section: next, sentence: i)
            }
            section = next
        }
        return nil
    }

    // MARK: Lock screen

    private func updateNowPlaying() {
        guard Self.remoteOwner === self else { return }
        let center = MPNowPlayingInfoCenter.default()
        guard state != .stopped, let spot else {
            center.nowPlayingInfo = nil
            #if os(macOS)
            center.playbackState = .stopped
            #endif
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: script.title(spot.section) ?? detail.summary.title,
            MPMediaItemPropertyAlbumTitle: detail.summary.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: state == .playing ? Double(rate) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let author = detail.summary.authors.first { info[MPMediaItemPropertyArtist] = author }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        center.nowPlayingInfo = info
        #if os(macOS)
        center.playbackState = state == .paused ? .paused : .playing
        #endif
    }

    private func loadArtwork() {
        guard artwork == nil, let cover = detail.summary.coverPath else { return }
        Task { [weak self] in
            guard let image = await Thumbnail.load(cover, maxPixels: 600) else { return }
            self?.artwork = Self.artwork(image)
            self?.updateNowPlaying()
        }
    }

    /// Several books can be open on a Mac; the lock screen and media keys go to the one that
    /// last started reading.
    private func claimRemote() {
        NotificationCenter.default.post(name: .yyAudioClaimed, object: self)
        guard Self.remoteOwner !== self else { return }
        Self.remoteOwner?.releaseRemote()
        Self.remoteOwner = self
        let center = MPRemoteCommandCenter.shared()
        let handlers: [(MPRemoteCommand, @MainActor @Sendable (Player) -> Void)] = [
            (center.playCommand, { $0.handleControl(.play) }),
            (center.pauseCommand, { $0.handleControl(.pause) }),
            (center.togglePlayPauseCommand, { $0.handleControl(.playPause) }),
            (center.nextTrackCommand, { $0.handleControl(.mediaNext) }),
            (center.previousTrackCommand, { $0.handleControl(.mediaPrevious) }),
            // The lock screen's and the car's 书签: the sentence just heard, highlighted.
            (center.bookmarkCommand, { $0.markHeard() }),
        ]
        for (command, action) in handlers {
            command.isEnabled = true
            let target = command.addTarget(handler: Self.command { [weak self] in
                // Any key while the timer fades out: 10 minutes more instead.
                guard let self else { return }
                if self.fading { self.extendSleep() } else { action(self) }
            })
            remoteTargets.append((command, target))
        }
        let speeds = center.changePlaybackRateCommand
        speeds.isEnabled = true
        speeds.supportedPlaybackRates = [0.75, 1, 1.25, 1.5, 2, 3]
        remoteTargets.append((speeds, speeds.addTarget(handler: Self.rateCommand { [weak self] in self?.rate = $0 })))
    }

    private func releaseRemote() {
        for (command, target) in remoteTargets { command.removeTarget(target) }
        remoteTargets = []
        if Self.remoteOwner === self { Self.remoteOwner = nil }
    }

    // AVFoundation and MediaPlayer call back on their own threads. These build the callbacks
    // outside the main actor, so they can run there, and hop to the main actor for the work.

    nonisolated private static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) -> @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void {
        { _ in Task { @MainActor in work() } }
    }

    nonisolated private static func command(_ work: @escaping @MainActor @Sendable () -> Void) -> @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { _ in
            Task { @MainActor in work() }
            return .success
        }
    }

    nonisolated private static func rateCommand(_ work: @escaping @MainActor @Sendable (Float) -> Void) -> @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { event in
            guard let rate = (event as? MPChangePlaybackRateCommandEvent)?.playbackRate else { return .commandFailed }
            Task { @MainActor in work(rate) }
            return .success
        }
    }

    nonisolated private static func artwork(_ cgImage: CGImage) -> MPMediaItemArtwork {
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        #if os(iOS)
        let image = UIImage(cgImage: cgImage)
        #else
        let image = NSImage(cgImage: cgImage, size: size)
        #endif
        return MPMediaItemArtwork(boundsSize: size) { _ in image }
    }
}

/// Plays a clip on its own, for 试听.
final class ClipPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var requestID = 0
    nonisolated(unsafe) private var claimObserver: (any NSObjectProtocol)?

    init() {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: Speech.format)
        claimObserver = NotificationCenter.default.addObserver(forName: .yyAudioClaimed, object: nil, queue: .main) { [weak self] note in
            let isOther = (note.object as AnyObject?) !== self
            MainActor.assumeIsolated {
                guard let self, isOther else { return }
                self.stop()
            }
        }
    }

    deinit {
        if let claimObserver { NotificationCenter.default.removeObserver(claimObserver) }
    }

    func beginClaim() -> Int {
        stop()
        NotificationCenter.default.post(name: .yyAudioClaimed, object: self)
        return requestID
    }

    func play(_ speech: Speech, ifCurrent token: Int? = nil) {
        if let token, token != requestID { return }
        if token == nil {
            NotificationCenter.default.post(name: .yyAudioClaimed, object: self)
        }
        #if os(iOS)
        Voices.activatePreviewSession()
        #endif
        node.stop()
        if !engine.isRunning {
            engine.prepare()
            do {
                try engine.start()
            } catch {
                engine.stop()
                engine.reset()
                engine.connect(node, to: engine.mainMixerNode, format: Speech.format)
                engine.prepare()
                try? engine.start()
            }
        }
        node.scheduleBuffer(speech.buffer, completionHandler: nil)
        node.play()
    }

    func stop() {
        requestID &+= 1
        node.stop()
    }
}

#if os(iOS)
/// Whether read-aloud / audiobook / podcast playback mixes with background music instead of
/// claiming exclusive long-form audio focus (which pauses when another music app switches tracks).
nonisolated enum AudioMixPrefs {
    static let key = "audio.mixWithOthers"
    static var mixWithOthers: Bool { UserDefaults.standard.bool(forKey: key) }

    /// Applies the `.playback` category using only documented `.playback`-valid options.
    /// `.allowAirPlay` and `.allowBluetoothA2DP` are implicit on `.playback` (valid only on
    /// `.playAndRecord` and otherwise fail with OSStatus -50). When mixing, explicitly sets
    /// `policy: .default` so transitioning away from `.longFormAudio` never fails with -50.
    static func applyPlaybackCategory(to session: AVAudioSession = .sharedInstance(), mix: Bool = mixWithOthers) throws {
        if mix {
            do {
                try session.setCategory(.playback, mode: .spokenAudio, policy: .default, options: [.mixWithOthers])
            } catch {
                try session.setCategory(.playback, mode: .default, policy: .default, options: [.mixWithOthers])
            }
        } else {
            do {
                try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio, options: [])
            } catch {
                // Fallback if `.longFormAudio` or `.spokenAudio` is rejected in the current
                // system/route state (e.g. iPadOS Picture-in-Picture or transitional Bluetooth profile).
                try session.setCategory(.playback, mode: .default, policy: .default, options: [])
            }
        }
    }

    static func activatePlaybackSession() throws {
        let session = AVAudioSession.sharedInstance()
        try applyPlaybackCategory(to: session)
        try session.setActive(true)
    }

    static func activatePodcastSession() {
        let session = AVAudioSession.sharedInstance()
        try? applyPlaybackCategory(to: session)
        try? session.setActive(true)
    }
}

extension Notification.Name {
    /// The phone was shaken (the window hears it while the app is in front).
    static let yyShake = Notification.Name("yuyue.shake")
}

extension UIWindow {
    override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { NotificationCenter.default.post(name: .yyShake, object: nil) }
        super.motionEnded(motion, with: event)
    }
}
#endif
