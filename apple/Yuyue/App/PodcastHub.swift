@preconcurrency import AVFoundation
import Foundation
import MediaPlayer
import Observation
import os
import Speech
import YuyueCore
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Search hit from Apple's public iTunes Podcast Search API (zero self-hosted server).
struct PodcastSearchHit: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let author: String
    let feedURL: String
    let artworkURL: String?
    let genre: String?
}

/// Unified Audio-Magazine & Private Studio store + player for Yuyue Podcast.
///
/// Owns:
/// - Desk (`书桌`) / Newsstand (`报刊栏`, rolling 14 days, zero unread badges) / Archive (`已留档`)
/// - External RSS subscriptions, OPML import, single-episode URL import, local audio import
/// - Real `AVPlayer` playback for external audio + `AVSpeechSynthesizer` spoken playback for
///   Private Studio episodes without pre-rendered audio files
/// - Blind clip-marking (`记这句 H` -> sentence-snapped `[t0, t1]` + optional local `.m4a` slice)
/// - Cut-in voice/text Q&A (`插话`) with `-24 dB` ducking & 3-second rewind resume
/// - Private Studio generation (`书房周刊` / `难书导读` / `跨书圆桌` / `生词外语`) with
///   physical non-spoiler truncation in Rust core and optional recurring schedule via `ShowSchedule`
@Observable
final class PodcastHub {
    private static let logger = Logger(subsystem: "app.yuyue", category: "PodcastHub")

    let core: YuyueCore
    let dataDir: URL

    // MARK: Stored data
    private(set) var channels: [PodcastChannel] = []
    private(set) var deskIssues: [PodcastIssue] = []
    private(set) var newsstandIssues: [PodcastIssue] = []
    private(set) var archiveIssues: [PodcastIssue] = []
    private(set) var clips: [PodcastClip] = []
    /// Live top-charts recommendations from Apple's public iTunes directory (cached in memory).
    private(set) var discoveredShows: [PodcastSearchHit] = []
    private(set) var isLoadingDiscovery = false
    private(set) var subscribingFeedURLs: Set<String> = []
    private(set) var loadingMoreChannelIDs: Set<String> = []
    private(set) var exhaustedChannelIDs: Set<String> = []

    // MARK: Active playback state
    private(set) var activeIssueID: String?
    private(set) var isPlaying = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    /// Unified audio speed presets matching Ebook (`ListenCard`), Audiobook, and `YYPlaybackRate.presets` (`0.8×–3.0×`).
    static let supportedRates: [Float] = YYPlaybackRate.presets.map(Float.init)
    nonisolated private static let rateKey = "podcast.rate"
    nonisolated static let stepModeKey = "podcast.stepBySentence"

    static func formatRate(_ r: Float) -> String {
        (r == r.rounded() ? String(format: "%.0f", r) : String(format: "%g", r)) + "×"
    }

    var rate: Float = 1.0 {
        didSet {
            let clamped = min(3.0, max(0.8, rate))
            if clamped != rate {
                rate = clamped
                return
            }
            UserDefaults.standard.set(rate, forKey: Self.rateKey)
            applyRate()
        }
    }
    /// Ducking during cut-in Q&A ("插话"): drops playback volume to -24 dB (~0.063).
    private(set) var isDucked = false
    /// Live on-device microphone voice capture state during cut-in Q&A ("语音插话").
    private(set) var isListeningInterrupt = false
    /// Normalized live microphone voice level (`0...1`) for subtle acoustic bars.
    private(set) var interruptVoiceLevel: CGFloat = 0
    /// Inline hint if microphone or speech recognition permission is unavailable.
    private(set) var interruptVoiceHint: String?
    /// Whether the companion is currently reading its cut-in answer aloud.
    private(set) var isSpeakingInterruptReply = false
    /// Currently highlighted sentence id in the Audio Magazine reader.
    private(set) var activeSentenceID: String?
    /// 逐句模式（每句读完自动停下，与阅读器 `Player.stepMode` 共享内核 `playback_after_sentence_end` 状态机）。
    var stepMode: Bool = false {
        didSet {
            guard stepMode != oldValue else { return }
            UserDefaults.standard.set(stepMode, forKey: Self.stepModeKey)
            if stepMode {
                if let id = activeIssueID {
                    followSentenceID = activeSentence(for: id)?.id
                }
            } else {
                followSentenceID = nil
            }
        }
    }
    /// Sentence-level playback state matching `yuyue-core/src/playback.rs`.
    private(set) var sentencePlayState: SentencePlayState = .stopped
    /// Sentence locked as the target for `stepMode`.
    private(set) var followSentenceID: String?
    /// Currently replaying micro-clip id (for `Today's Review` & sidebar `原声摘`).
    private(set) var playingClipID: String?

    // MARK: Transcript & side notes cache for active/opened issue
    private(set) var transcripts: [String: [MagazineSentence]] = [:]
    private(set) var highlightIDs: [String: Set<String>] = [:]
    private(set) var interrupts: [String: [PodcastInterrupt]] = [:]

    // MARK: Async task states
    private(set) var isGeneratingStudio = false
    private(set) var studioStatus: String?
    /// Episode IDs currently downloading audio to offline cache (`podcast_hub/cache/`).
    private(set) var downloadingAudioIDs: Set<String> = []
    /// Fractional download progress (`0...1`) keyed by episode ID.
    private(set) var audioDownloadProgress: [String: Double] = [:]
    /// Bumped whenever an offline podcast audio file is cached or removed so views refresh.
    private(set) var downloadedCacheRevision: Int = 0
    @ObservationIgnored private var audioDownloadTasks: [String: Task<URL, Error>] = [:]

    struct DownloadedEpisode: Identifiable, Equatable, Sendable {
        let issueID: String
        let title: String
        let showTitle: String
        /// Local offline audio file (`podcast_hub/cache/` or local imported file), or `nil` when transcript-only.
        let url: URL?
        /// True when `url` lives in `podcast_hub/cache/` and can be safely removed via `removeDownloadedAudio`.
        let isCachedAudio: Bool
        let fileSize: Int64
        let modifiedAt: Date
        let hasRemoteAudio: Bool
        let hasTranscript: Bool
        let issue: PodcastIssue?

        var id: String { issueID }
        var hasOfflineAudio: Bool { url != nil }
        var hasAudio: Bool { url != nil || hasRemoteAudio }
    }
    private(set) var isTranscribingIssueID: String?
    private(set) var transcribeStatus: String?
    private(set) var fetchingTranscriptIssueID: String?
    /// Issues already auto-attempted, cancelled, or manually supplied with subtitles in this session.
    private(set) var autoTranscribeSkippedIDs: Set<String> = []
    private(set) var isAddingFeed = false
    private(set) var addError: String?
    private(set) var lastNotice: String?

    /// Selected Private Studio host voice preset (`studio-duo-zh`, `studio-duo-en`, `studio-solo-zh`, or `cloned:<id>`).
    var studioVoiceStyle: String {
        didSet { UserDefaults.standard.set(studioVoiceStyle, forKey: "podcast.studioVoiceStyle") }
    }
    /// Persistent per-voice-card toggle in the Voices drawer (`voiceID -> Bool`).
    private(set) var rememberedVoices: [String: Bool]
    /// Per-episode independent listening volume (defaults to following system volume; 0%–150%).
    private(set) var volumeCache: [String: BookVolumeState] = [:]
    @ObservationIgnored private var lastNonZeroVolumes: [String: Float] = [:]
    /// External presentation request on iOS when tapping the floating Podcast mini-player bar.
    var requestedOpenIssueID: String?
    /// True while CoreAudio / microphone hardware is spinning up on a background queue (prevents double-tap stalls).
    var isStartingVoiceInterrupt = false

    // MARK: Private audio engines
    @ObservationIgnored private var avPlayer: AVPlayer?
    @ObservationIgnored private var voiceSessionToken: UInt64 = 0
    @ObservationIgnored private let audioTap = VoiceTap(gain: 1, clearer: false)
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var itemEndObserver: NSObjectProtocol?
    @ObservationIgnored private var clipPlayer: AVAudioPlayer?
    @ObservationIgnored private var _pcmPlayer: PodcastPCMPlayer?
    private var pcmPlayer: PodcastPCMPlayer {
        if let existing = _pcmPlayer { return existing }
        let created = PodcastPCMPlayer()
        _pcmPlayer = created
        return created
    }
    @ObservationIgnored private var studioSpeechTask: Task<Void, Never>?
    @ObservationIgnored private var transcribeTask: Task<Void, Never>?
    @ObservationIgnored private var studioSynth: AVSpeechSynthesizer?
    @ObservationIgnored private var studioDelegate: StudioSpeechDelegate?
    @ObservationIgnored private var voiceCapture: PodcastVoiceCapture?
    @ObservationIgnored private var offlineVoiceRecorder: SampleRecorder?
    @ObservationIgnored private var offlineVoiceLang: String = "auto"
    @ObservationIgnored private var offlineVoiceCallback: (@MainActor (String) -> Void)?
    @ObservationIgnored private var offlineVoiceMeterTask: Task<Void, Never>?
    @ObservationIgnored private var replySynth: AVSpeechSynthesizer?
    @ObservationIgnored private var lastSavedPositionAt: Date = .distantPast
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var remoteTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var ownsRemote = false

    init(core: YuyueCore, dataDir: URL) {
        self.core = core
        self.dataDir = dataDir
        let savedRate = UserDefaults.standard.float(forKey: Self.rateKey)
        self.rate = savedRate >= 0.8 ? min(3.0, savedRate) : 1.0
        self.stepMode = UserDefaults.standard.bool(forKey: Self.stepModeKey)
        self.studioVoiceStyle = UserDefaults.standard.string(forKey: "podcast.studioVoiceStyle") ?? "studio-duo-zh"
        self.rememberedVoices = (UserDefaults.standard.dictionary(forKey: "podcast.rememberedVoices") as? [String: Bool]) ?? [:]
        reload(clearCache: false, eagerTranscript: false)
        setupAudioObservers()
    }

    // MARK: Queries

    var activeIssue: PodcastIssue? {
        if let id = activeIssueID {
            return issue(id)
        }
        return deskIssues.first(where: { $0.positionSec > 0 }) ?? deskIssues.first
    }

    /// Deduplicated union of Desk, Newsstand, and Archive issues in priority order.
    var allIssues: [PodcastIssue] {
        var seen = Set<String>()
        return (deskIssues + newsstandIssues + archiveIssues).filter { seen.insert($0.id).inserted }
    }

    /// Issues currently in progress (active playback or resumed position on Desk).
    var inProgressIssues: [PodcastIssue] {
        var result: [PodcastIssue] = []
        if let current = activeIssue {
            result.append(current)
        }
        for item in deskIssues where item.id != activeIssue?.id && item.positionSec > 0 {
            result.append(item)
        }
        return result
    }

    /// All Private Studio ("书房电台") issues across Desk and Archive.
    var studioIssues: [PodcastIssue] {
        allIssues.filter { $0.studioKind != nil }
    }

    /// Current live transcript sentence for tabletop preview, falling back to the first spoken line.
    func activeSentence(for issueID: String) -> MagazineSentence? {
        let sents = sentences(for: issueID)
        guard !sents.isEmpty else { return nil }
        if activeIssueID == issueID, let aid = activeSentenceID,
           let match = sents.first(where: { $0.id == aid }) {
            return match
        }
        let pos = activeIssueID == issueID ? currentTime : (issue(issueID)?.positionSec ?? 0)
        return sents.first(where: { pos >= $0.t0 && pos <= $0.t1 }) ?? sents.first
    }

    func setStepMode(_ on: Bool, for issueID: String? = nil) {
        stepMode = on
        if on, let targetID = issueID ?? activeIssueID {
            followSentenceID = activeSentence(for: targetID)?.id
        }
    }

    /// Unified sentence-level control matching Reader's `Player.swift` via core `playbackControlAction`.
    func handleStepControl(_ input: StepControlInput, for issue: PodcastIssue) {
        let curState: SentencePlayState = activeIssueID == issue.id ? sentencePlayState : .stopped
        if curState == .stopped, stepMode {
            switch input {
            case .next:
                stepSentence(by: 1, for: issue, play: true)
                return
            case .previous, .mediaPrevious:
                stepSentence(by: -1, for: issue, play: true)
                return
            default:
                break
            }
        }
        let action = playbackControlAction(
            state: curState,
            stepMode: stepMode,
            input: input,
            headphoneMarksHeard: false
        )
        switch action {
        case .noOp, .markHeard:
            break
        case .pauseMid:
            pause()
        case .resumeMid:
            resumeOrStart(issue)
        case .startFromScreen:
            if let sent = activeSentence(for: issue.id) {
                jump(to: sent, at: sent.t0, in: issue)
            } else {
                start(issue, from: issue.positionSec)
            }
        case .replayCurrent:
            replayCurrentSentence(for: issue)
        case .finishCurrent:
            finishCurrentSentence(for: issue)
        case .nextAndPlay:
            stepSentence(by: 1, for: issue, play: true)
        case .nextStayPaused:
            stepSentence(by: 1, for: issue, play: false)
        case .previousAndPlay:
            stepSentence(by: -1, for: issue, play: true)
        case .previousStayPaused:
            stepSentence(by: -1, for: issue, play: false)
        }
    }

    func replayCurrentSentence(for issue: PodcastIssue) {
        guard let sent = activeSentence(for: issue.id) else {
            start(issue, from: max(0, currentTime - 5))
            return
        }
        jump(to: sent, at: sent.t0, in: issue)
    }

    func finishCurrentSentence(for issue: PodcastIssue) {
        guard let sent = activeSentence(for: issue.id) else {
            pause()
            return
        }
        activeIssueID = issue.id
        activeSentenceID = sent.id
        followSentenceID = stepMode ? sent.id : nil
        currentTime = sent.t1
        pause(asEndOfSentence: true)
        if let avPlayer {
            let cm = CMTime(seconds: sent.t1, preferredTimescale: 600)
            avPlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func stepSentence(by delta: Int, for issue: PodcastIssue, play: Bool = true) {
        let spoken = sentences(for: issue.id).filter { $0.skipReason == nil }
        guard !spoken.isEmpty else {
            skip(by: Double(delta) * 10.0)
            return
        }
        let curID = (activeIssueID == issue.id ? (followSentenceID ?? activeSentenceID) : nil)
            ?? activeSentence(for: issue.id)?.id
        let curIdx = curID.flatMap { id in spoken.firstIndex(where: { $0.id == id }) } ?? 0
        let nextIdx = max(0, min(spoken.count - 1, curIdx + delta))
        let target = spoken[nextIdx]
        if play {
            jump(to: target, at: target.t0, in: issue)
        } else {
            activeIssueID = issue.id
            activeSentenceID = target.id
            followSentenceID = stepMode ? target.id : nil
            seek(to: target.t0)
            sentencePlayState = .pausedMid
        }
    }

    private func resumeOrStart(_ issue: PodcastIssue) {
        if activeIssueID == issue.id, avPlayer != nil, !shouldPlayTranslatedScript(for: issue) {
            claimRemote()
            applyPlaybackVolume()
            avPlayer?.playImmediately(atRate: rate)
            isPlaying = true
            sentencePlayState = .playing
            updateNowPlaying(issue)
        } else {
            start(issue, from: activeIssueID == issue.id ? currentTime : issue.positionSec)
        }
    }

    // MARK: Per-Episode Independent Volume (0%–150%)

    func volumeState(for issueID: String) -> BookVolumeState {
        if let cached = volumeCache[issueID] { return cached }
        return BookVolumeStore.load(bookID: issueID)
    }

    func setFollowSystemVolume(_ follow: Bool, for issueID: String) {
        let current = volumeState(for: issueID)
        guard current.followSystem != follow else { return }
        let next = BookVolumeState(followSystem: follow, volume: current.clampedVolume)
        volumeCache[issueID] = next
        BookVolumeStore.save(bookID: issueID, state: next)
        if activeIssueID == issueID {
            applyPlaybackVolume()
        }
    }

    func setIssueVolume(_ value: Float, for issueID: String) {
        let clamped = BookVolumeStore.clamp(value)
        if clamped >= BookVolumeStore.minRestoreVolume {
            lastNonZeroVolumes[issueID] = clamped
        }
        let next = BookVolumeState(followSystem: false, volume: clamped)
        volumeCache[issueID] = next
        BookVolumeStore.save(bookID: issueID, state: next)
        if activeIssueID == issueID {
            applyPlaybackVolume()
        }
    }

    func toggleMute(for issueID: String) {
        let current = volumeState(for: issueID)
        let last = lastNonZeroVolumes[issueID] ?? (
            current.clampedVolume >= BookVolumeStore.minRestoreVolume
                ? current.clampedVolume
                : BookVolumeStore.defaultRestoreVolume
        )
        let result = BookVolumeStore.toggleMute(current: current, lastNonZero: last)
        lastNonZeroVolumes[issueID] = result.remembered
        volumeCache[issueID] = result.state
        BookVolumeStore.save(bookID: issueID, state: result.state)
        if activeIssueID == issueID {
            applyPlaybackVolume()
        }
    }

    func resolvedPlaybackGain(for issueID: String?) -> BookPlaybackGain {
        let state = issueID.map { volumeState(for: $0) } ?? BookVolumeState()
        return BookVolumeStore.resolvePlaybackGain(
            baseGain: 1,
            state: state,
            fadeFactor: isDucked ? 0.065 : 1.0
        )
    }

    private func applyPlaybackVolume() {
        let resolved = resolvedPlaybackGain(for: activeIssueID)
        avPlayer?.volume = resolved.linearVolume
        audioTap.gain = resolved.boostGain
        _pcmPlayer?.setVolume(resolved)
    }

    func isVoiceRemembered(_ id: String) -> Bool {
        rememberedVoices[id] ?? true
    }

    func setVoiceRemembered(_ id: String, _ on: Bool) {
        rememberedVoices[id] = on
        UserDefaults.standard.set(rememberedVoices, forKey: "podcast.rememberedVoices")
    }

    /// True only when an issue genuinely carries bilingual / cross-lingual sentence tracks.
    func supportsTrackSwitch(_ issue: PodcastIssue) -> Bool {
        if issue.studioKind == .vocabRadio || issue.fidelity == .l3CrossLingual {
            return true
        }
        return sentences(for: issue.id).contains {
            ($0.textTrans?.isEmpty == false) || ($0.coachNote?.isEmpty == false)
        }
    }

    private func shouldPlayTranslatedScript(for issue: PodcastIssue) -> Bool {
        guard issue.track == .dub else { return false }
        return sentences(for: issue.id).contains { ($0.textTrans?.isEmpty == false) }
    }

    func setTrack(_ track: PodcastTrack, for issue: PodcastIssue) {
        setViewMode(issueID: issue.id, edition: issue.edition, track: track)
        guard activeIssueID == issue.id, isPlaying, let refreshed = self.issue(issue.id) else { return }
        start(refreshed, from: currentTime)
    }

    func toggleSavedLater(_ issue: PodcastIssue) {
        if issue.placement == .archive {
            move(issue, to: .desk)
            lastNotice = String(localized: "已移回收听台")
        } else {
            move(issue, to: .archive)
            lastNotice = String(localized: "已存入稍后听")
        }
    }

    func issue(_ id: String) -> PodcastIssue? {
        deskIssues.first(where: { $0.id == id })
            ?? newsstandIssues.first(where: { $0.id == id })
            ?? archiveIssues.first(where: { $0.id == id })
            ?? (try? core.podcastIssue(issueId: id))
    }

    func sentences(for issueID: String) -> [MagazineSentence] {
        if let cached = transcripts[issueID] { return cached }
        let loaded = core.podcastTranscript(issueId: issueID)
        transcripts[issueID] = loaded
        return loaded
    }

    func highlightSet(for issueID: String) -> Set<String> {
        if let cached = highlightIDs[issueID] { return cached }
        let set = Set(core.podcastHighlightSentenceIds(issueId: issueID))
        highlightIDs[issueID] = set
        return set
    }

    func interrupts(for issueID: String) -> [PodcastInterrupt] {
        if let cached = interrupts[issueID] { return cached }
        let loaded = (try? core.podcastInterrupts(issueId: issueID)) ?? []
        interrupts[issueID] = loaded
        return loaded
    }

    func clips(for issueID: String) -> [PodcastClip] {
        clips.filter { $0.issueId == issueID }
    }

    func mentions(for book: BookSummary) -> [BookPodcastMention] {
        (try? core.podcastMentionsForBook(bookId: book.id, bookTitle: book.title)) ?? []
    }

    func reload(clearCache: Bool = false, eagerTranscript: Bool = true) {
        if clearCache {
            transcripts.removeAll()
            highlightIDs.removeAll()
            interrupts.removeAll()
        } else {
            transcripts = transcripts.filter { !$0.value.isEmpty }
        }
        channels = (try? core.podcastChannels()) ?? []
        deskIssues = (try? core.podcastIssues(placement: .desk)) ?? []
        newsstandIssues = (try? core.podcastIssues(placement: .newsstand)) ?? []
        archiveIssues = (try? core.podcastIssues(placement: .archive)) ?? []
        clips = (try? core.podcastClips(issueId: nil)) ?? []

        if activeIssueID == nil,
           let preferred = deskIssues.first(where: { $0.positionSec > 0 }) ?? deskIssues.first {
            activeIssueID = preferred.id
            currentTime = preferred.positionSec
            duration = Double(preferred.durationSec)
            if eagerTranscript { updateActiveSentence() }
        } else if !isPlaying, let id = activeIssueID, let cur = issue(id) {
            currentTime = cur.positionSec
            duration = Double(cur.durationSec)
            if eagerTranscript { updateActiveSentence() }
        }
    }

    // MARK: Placement & Management

    func move(_ issue: PodcastIssue, to placement: PodcastPlacement) {
        try? core.podcastSetPlacement(issueId: issue.id, placement: placement)
        reload()
    }

    func delete(_ issue: PodcastIssue) {
        if activeIssueID == issue.id { stop() }
        try? core.podcastDeleteIssue(issueId: issue.id)
        transcripts.removeValue(forKey: issue.id)
        interrupts.removeValue(forKey: issue.id)
        reload()
    }

    func setViewMode(issueID: String, edition: PodcastEdition, track: PodcastTrack) {
        try? core.podcastSetViewMode(issueId: issueID, edition: edition, track: track)
        reload()
    }

    // MARK: Search, Subscribe, Single-Import, OPML & Local Audio

    static func searchITunes(query: String) async -> [PodcastSearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty,
              let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://itunes.apple.com/search?media=podcast&limit=12&term=\(encoded)")
        else { return [] }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            struct Resp: Decodable {
                struct Item: Decodable {
                    let collectionId: Int?
                    let collectionName: String?
                    let artistName: String?
                    let feedUrl: String?
                    let artworkUrl600: String?
                    let artworkUrl100: String?
                    let primaryGenreName: String?
                }
                let results: [Item]
            }
            let decoded = try JSONDecoder().decode(Resp.self, from: data)
            return decoded.results.compactMap { item in
                guard let feed = item.feedUrl, !feed.isEmpty, let title = item.collectionName else { return nil }
                return PodcastSearchHit(
                    id: item.collectionId.map(String.init) ?? feed,
                    title: title,
                    author: item.artistName ?? "",
                    feedURL: feed,
                    artworkURL: item.artworkUrl600 ?? item.artworkUrl100,
                    genre: item.primaryGenreName
                )
            }
        } catch {
            logger.error("iTunes search failed: \(error.localizedDescription)")
            return []
        }
    }

    /// Fetches live featured podcasts from Apple's public top-charts RSS + iTunes Lookup API
    /// (zero self-hosted backend), so the Podcast Home can show real, one-click subscribable shows.
    func loadDiscoveryIfNeeded() async {
        guard discoveredShows.isEmpty, !isLoadingDiscovery else { return }
        isLoadingDiscovery = true
        defer { isLoadingDiscovery = false }

        let preferCN = Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? true
        let country = preferCN ? "cn" : "us"
        guard let chartURL = URL(string: "https://itunes.apple.com/\(country)/rss/toppodcasts/limit=10/json") else {
            return
        }
        do {
            let (chartData, _) = try await URLSession.shared.data(from: chartURL)
            struct ChartResp: Decodable {
                struct Feed: Decodable {
                    struct Entry: Decodable {
                        struct IDBox: Decodable {
                            struct Attrs: Decodable {
                                let imId: String?
                                enum CodingKeys: String, CodingKey { case imId = "im:id" }
                            }
                            let attributes: Attrs?
                        }
                        let id: IDBox?
                    }
                    let entry: [Entry]?
                }
                let feed: Feed?
            }
            let chart = try JSONDecoder().decode(ChartResp.self, from: chartData)
            let ids = (chart.feed?.entry ?? []).compactMap { $0.id?.attributes?.imId }.prefix(8)
            guard !ids.isEmpty,
                  let lookupURL = URL(string: "https://itunes.apple.com/lookup?id=\(ids.joined(separator: ","))&country=\(country)")
            else { return }

            let (lookupData, _) = try await URLSession.shared.data(from: lookupURL)
            struct LookupResp: Decodable {
                struct Item: Decodable {
                    let collectionId: Int?
                    let collectionName: String?
                    let artistName: String?
                    let feedUrl: String?
                    let artworkUrl600: String?
                    let artworkUrl100: String?
                    let primaryGenreName: String?
                }
                let results: [Item]
            }
            let decoded = try JSONDecoder().decode(LookupResp.self, from: lookupData)
            var seen = Set<String>()
            let resolved = decoded.results.compactMap { item -> PodcastSearchHit? in
                guard let feed = item.feedUrl, !feed.isEmpty,
                      let title = item.collectionName, !title.isEmpty,
                      seen.insert(feed).inserted
                else { return nil }
                return PodcastSearchHit(
                    id: item.collectionId.map(String.init) ?? feed,
                    title: title,
                    author: item.artistName ?? "",
                    feedURL: feed,
                    artworkURL: item.artworkUrl600 ?? item.artworkUrl100,
                    genre: item.primaryGenreName
                )
            }
            if !resolved.isEmpty {
                discoveredShows = Array(resolved.prefix(6))
            }
        } catch {
            Self.logger.error("discovery load failed: \(error.localizedDescription)")
        }
    }

    @discardableResult
    func subscribeFeaturedShow(_ hit: PodcastSearchHit) async -> Bool {
        guard !subscribingFeedURLs.contains(hit.feedURL) else { return false }
        subscribingFeedURLs.insert(hit.feedURL)
        defer { subscribingFeedURLs.remove(hit.feedURL) }
        return await subscribeRSS(urlString: hit.feedURL, putLatestOnDesk: true)
    }

    @discardableResult
    func subscribeRSS(urlString: String, putLatestOnDesk: Bool = true, trackAdd: Bool = true) async -> Bool {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            addError = String(localized: "链接格式不正确")
            return false
        }
        isAddingFeed = true
        addError = nil
        defer { isAddingFeed = false }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            req.setValue("YuyuePodcast/1.0", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            let body = String(decoding: data, as: UTF8.self)
            let ct = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""

            // Direct audio file link -> import straight onto Desk.
            let lowerURL = trimmed.lowercased()
            if ct.contains("audio/") || lowerURL.hasSuffix(".mp3") || lowerURL.hasSuffix(".m4a") || lowerURL.hasSuffix(".aac") {
                let name = url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? String(localized: "单集音频")
                _ = try core.podcastImportSingleIssue(
                    title: name,
                    showTitle: url.host() ?? String(localized: "单集导入"),
                    summary: "",
                    shownotes: "",
                    audioUrl: trimmed,
                    localAudioPath: nil,
                    artworkUrl: nil,
                    durationSec: 0,
                    language: "auto",
                    source: .singleImport
                )
                reload()
                if trackAdd { AirTraffic.trackAudioFeatureUsed(kind: "podcast_added") }
                return true
            }

            // Try RSS first; if HTML webpage, extract single episode or discover embedded RSS.
            let coreRef = core
            let parsed = await Self.parseAndUpsertFeed(
                core: coreRef,
                body: body,
                trimmed: trimmed,
                putLatestOnDesk: putLatestOnDesk
            )
            switch parsed {
            case .rss(let channelID, let feed):
                exhaustedChannelIDs.remove(channelID)
                reload()
                if trackAdd { AirTraffic.trackAudioFeatureUsed(kind: "podcast_added") }
                // Prefetch Podcasting 2.0 transcript if the top episode provides one.
                if let firstEp = feed.episodes.first, let tx = firstEp.transcripts.first,
                   let issue = deskIssues.first(where: { $0.audioUrl == firstEp.audioUrl }) ?? newsstandIssues.first(where: { $0.audioUrl == firstEp.audioUrl }) {
                    await fetchRemoteTranscript(for: issue.id, urlString: tx.url, mime: tx.mimeType)
                }
                return true
            case .web(let web):
                if let audio = web.audioUrl, !audio.isEmpty {
                    _ = try core.podcastImportSingleIssue(
                        title: web.title,
                        showTitle: web.showTitle,
                        summary: web.summary,
                        shownotes: web.summary,
                        audioUrl: audio,
                        localAudioPath: nil,
                        artworkUrl: web.artworkUrl,
                        durationSec: web.durationSec,
                        language: "auto",
                        source: .singleImport
                    )
                    reload()
                    if trackAdd { AirTraffic.trackAudioFeatureUsed(kind: "podcast_added") }
                    return true
                }
                if let rss = web.rssUrl, let resolved = URL(string: rss, relativeTo: url)?.absoluteString {
                    return await subscribeRSS(urlString: resolved, putLatestOnDesk: putLatestOnDesk, trackAdd: trackAdd)
                }
                addError = String(localized: "未在此链接中找到音频或 RSS 订阅源")
                return false
            }
        } catch {
            addError = Library.userMessage(for: error, fallback: String(localized: "无法解析该链接，请检查网络或地址后重试"))
            return false
        }
    }

    private nonisolated enum FeedParseOutcome: Sendable {
        case rss(channelID: String, feed: ParsedPodcastFeed)
        case web(ParsedWebEpisode)
    }

    @concurrent nonisolated private static func parseAndUpsertFeed(
        core: YuyueCore,
        body: String,
        trimmed: String,
        putLatestOnDesk: Bool
    ) async -> FeedParseOutcome {
        if let feed = try? parsePodcastRss(xml: body), !feed.episodes.isEmpty,
           let channel = try? core.podcastUpsertChannelFromFeed(feedUrl: trimmed, feed: feed, putLatestOnDesk: putLatestOnDesk) {
            return .rss(channelID: channel.id, feed: feed)
        }
        return .web(parseEpisodeWebpage(html: body, pageUrl: trimmed))
    }

    func refreshAllChannels() async {
        for ch in channels {
            _ = await subscribeRSS(urlString: ch.feedUrl, putLatestOnDesk: false, trackAdd: false)
        }
    }

    func refreshChannel(_ channel: PodcastChannel) async {
        _ = await subscribeRSS(urlString: channel.feedUrl, putLatestOnDesk: false, trackAdd: false)
        exhaustedChannelIDs.remove(channel.id)
    }

    func unsubscribeImpact(for channel: PodcastChannel) -> PodcastUnsubscribeImpact {
        (try? core.podcastUnsubscribeImpact(channelId: channel.id))
            ?? PodcastUnsubscribeImpact(
                totalEpisodes: 0,
                keptSavedEpisodes: 0,
                removableEpisodes: 0,
                preservedClips: 0
            )
    }

    @discardableResult
    func unsubscribe(channel: PodcastChannel, keepSaved: Bool) -> PodcastUnsubscribeReceipt? {
        guard let receipt = try? core.podcastUnsubscribeChannel(channelId: channel.id, keepSaved: keepSaved) else {
            return nil
        }
        let removedSet = Set(receipt.removedIssueIds)
        if let activeID = activeIssueID, removedSet.contains(activeID) {
            stop()
            activeIssueID = nil
        }
        for id in receipt.removedIssueIds {
            transcripts.removeValue(forKey: id)
            highlightIDs.removeValue(forKey: id)
            interrupts.removeValue(forKey: id)
        }
        exhaustedChannelIDs.remove(channel.id)
        loadingMoreChannelIDs.remove(channel.id)
        reload()
        return receipt
    }

    func restoreUnsubscribedChannel(_ receipt: PodcastUnsubscribeReceipt) {
        try? core.podcastRestoreChannel(channelId: receipt.channelId, issueIds: receipt.removedIssueIds)
        reload()
    }

    func channel(forShowKey key: String) -> PodcastChannel? {
        channels.first { ($0.title.isEmpty ? $0.id : $0.title) == key }
    }

    @discardableResult
    func loadMoreEpisodes(for channel: PodcastChannel) async -> Int {
        guard !loadingMoreChannelIDs.contains(channel.id),
              let url = URL(string: channel.feedUrl)
        else { return 0 }
        loadingMoreChannelIDs.insert(channel.id)
        defer { loadingMoreChannelIDs.remove(channel.id) }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 25
            req.setValue("YuyuePodcast/1.0", forHTTPHeaderField: "User-Agent")
            let (data, _) = try await URLSession.shared.data(for: req)
            let body = String(decoding: data, as: UTF8.self)
            let feed = try parsePodcastRss(xml: body)
            let existing = allIssues.filter { $0.channelId == channel.id }
            let existingAudio = Set(existing.compactMap(\.audioUrl))
            let existingTitles = Set(existing.map(\.title))
            let lastMatchedIdx = feed.episodes.lastIndex {
                existingAudio.contains($0.audioUrl) || existingTitles.contains($0.title)
            }
            let startIdx = (lastMatchedIdx ?? -1) + 1
            let remaining = Array(feed.episodes.dropFirst(startIdx))
            let batch = Array(remaining.prefix(20))
            if batch.isEmpty {
                exhaustedChannelIDs.insert(channel.id)
                lastNotice = String(localized: "已加载该节目全部往期")
                return 0
            }
            let beforeCount = allIssues.count
            let batchFeed = ParsedPodcastFeed(
                title: feed.title,
                author: feed.author,
                summary: feed.summary,
                language: feed.language,
                link: feed.link,
                artworkUrl: feed.artworkUrl,
                episodes: batch
            )
            _ = try core.podcastUpsertChannelFromFeed(feedUrl: channel.feedUrl, feed: batchFeed, putLatestOnDesk: false)
            reload()
            let added = max(0, allIssues.count - beforeCount)
            if remaining.count <= batch.count {
                exhaustedChannelIDs.insert(channel.id)
            }
            if added > 0 {
                lastNotice = String(localized: "已加载 \(added) 期往期节目")
            } else {
                exhaustedChannelIDs.insert(channel.id)
                lastNotice = String(localized: "已加载该节目全部往期")
            }
            return added
        } catch {
            Self.logger.error("loadMoreEpisodes failed: \(error.localizedDescription)")
            lastNotice = Library.userMessage(for: error, fallback: String(localized: "加载往期节目失败，请稍后重试"))
            return 0
        }
    }

    func importOPML(from fileURL: URL) async -> Int {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer { if accessed { fileURL.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: fileURL),
              let xml = String(data: data, encoding: .utf8),
              let feeds = try? parsePodcastOpml(xml: xml)
        else {
            addError = String(localized: "无法读取这个 OPML 文件")
            return 0
        }
        var okCount = 0
        for item in feeds.prefix(25) {
            if await subscribeRSS(urlString: item.xmlUrl, putLatestOnDesk: okCount < 2, trackAdd: false) {
                okCount += 1
            }
        }
        if okCount > 0 { AirTraffic.trackAudioFeatureUsed(kind: "podcast_added") }
        return okCount
    }

    func importLocalAudio(from fileURL: URL) async -> PodcastIssue? {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer { if accessed { fileURL.stopAccessingSecurityScopedResource() } }
        do {
            let destDir = dataDir.appending(path: "podcast_hub/local", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
            let dest = destDir.appending(path: "\(UUID().uuidString.prefix(8))-\(fileURL.lastPathComponent)")
            try FileManager.default.copyItem(at: fileURL, to: dest)
            let asset = AVURLAsset(url: dest)
            let dur = (try? await asset.load(.duration))?.seconds ?? 0
            let title = fileURL.deletingPathExtension().lastPathComponent
            let issue = try core.podcastImportSingleIssue(
                title: title,
                showTitle: String(localized: "本地音频"),
                summary: String(localized: "已加入收听台 · 可随时听读与摘录"),
                shownotes: "",
                audioUrl: nil,
                localAudioPath: dest.path(percentEncoded: false),
                artworkUrl: nil,
                durationSec: UInt32(max(0, dur.rounded())),
                language: "auto",
                source: .localAudio
            )
            // Automatically attach a same-stem subtitle file (.srt / .vtt / .lrc / .json) beside the audio if readable.
            var autoSubCount: UInt32 = 0
            let stemURL = fileURL.deletingPathExtension()
            for ext in ["srt", "vtt", "lrc", "json"] {
                let candidate = stemURL.appendingPathExtension(ext)
                if FileManager.default.isReadableFile(atPath: candidate.path(percentEncoded: false)),
                   let subData = try? Data(contentsOf: candidate),
                   !subData.isEmpty,
                   let count = try? core.podcastImportSubtitleBytes(
                       issueId: issue.id,
                       bytes: subData,
                       fileNameOrMime: candidate.lastPathComponent
                   ),
                   count > 0 {
                    autoSubCount = count
                    transcripts.removeValue(forKey: issue.id)
                    highlightIDs.removeValue(forKey: issue.id)
                    break
                }
            }
            reload()
            if autoSubCount > 0 {
                lastNotice = String(localized: "已自动关联同名字幕（共 \(autoSubCount) 句）")
            }
            AirTraffic.trackAudioFeatureUsed(kind: "podcast_added")
            return issue
        } catch {
            addError = Library.userMessage(for: error, fallback: String(localized: "导入音频文件失败，请确认文件完整后重试"))
            return nil
        }
    }

    @discardableResult
    func importSubtitle(from fileURL: URL, for issueID: String) async -> Int {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer { if accessed { fileURL.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: fileURL)
            autoTranscribeSkippedIDs.insert(issueID)
            if isTranscribingIssueID == issueID {
                cancelTranscription()
            }
            let count = try core.podcastImportSubtitleBytes(
                issueId: issueID,
                bytes: data,
                fileNameOrMime: fileURL.lastPathComponent
            )
            transcripts[issueID] = core.podcastTranscript(issueId: issueID)
            highlightIDs.removeValue(forKey: issueID)
            reload()
            lastNotice = String(localized: "已导入字幕（共 \(count) 句），支持逐字逐行跟读")
            return Int(count)
        } catch {
            lastNotice = Library.userMessage(for: error, fallback: String(localized: "字幕导入失败，请确认字幕格式有效后重试"))
            return 0
        }
    }

    /// Returns true when opening this episode without subtitles can immediately start on-device
    /// transcription without triggering an unsolicited model download or blocking permission dialog.
    func canAutoTranscribe(_ issue: PodcastIssue) -> Bool {
        guard issue.studioKind == nil else { return false }
        let hasAudio = (issue.localAudioPath?.isEmpty == false) || (issue.audioUrl?.isEmpty == false)
        guard hasAudio else { return false }
        let lang = CohereListener.normalizeRequestLanguage(issue.language)
        if CohereListener.shouldUse(dataDir: dataDir, lang: lang) { return true }
        if CohereListener.enginePref == .cohere,
           CohereListener.runtimeAvailable(),
           CohereListener.supportsLanguage(lang) {
            return false
        }
        return Transcriber.availableWithoutPrompt
    }

    /// True when the episode prefers Cohere 2.0 on-device ASR whose model file has not been downloaded yet.
    func needsModelDownloadForAutoTranscribe(_ issue: PodcastIssue) -> Bool {
        let lang = CohereListener.normalizeRequestLanguage(issue.language)
        return CohereListener.enginePref == .cohere
            && CohereListener.runtimeAvailable()
            && CohereListener.supportsLanguage(lang)
            && !CohereListener.installed(dataDir)
    }

    /// Ensures an opened episode gets subtitles automatically: official RSS transcript first when linked,
    /// then immediate focus-first on-device generation if ready and not already attempted/cancelled.
    func ensureTranscriptIfNeeded(for issue: PodcastIssue) async {
        guard !Task.isCancelled, isTranscribingIssueID != issue.id, sentences(for: issue.id).isEmpty, issue.studioKind == nil else { return }
        await fetchRemoteTranscriptIfNeeded(for: issue)
        guard !Task.isCancelled, sentences(for: issue.id).isEmpty,
              let latest = self.issue(issue.id),
              canAutoTranscribe(latest),
              !autoTranscribeSkippedIDs.contains(latest.id),
              isTranscribingIssueID == nil
        else { return }
        autoTranscribeSkippedIDs.insert(latest.id)
        await startTranscription(issueID: latest.id, automatic: true)?.value
    }

    func fetchRemoteTranscriptIfNeeded(for issue: PodcastIssue) async {
        guard sentences(for: issue.id).isEmpty,
              let urlString = issue.transcriptUrl,
              !urlString.isEmpty,
              fetchingTranscriptIssueID != issue.id
        else { return }
        await fetchRemoteTranscript(for: issue.id, urlString: urlString, mime: issue.transcriptMime ?? urlString)
    }

    func fetchRemoteTranscript(for issueID: String, urlString: String, mime: String) async {
        guard !Task.isCancelled, let url = URL(string: urlString) else { return }
        fetchingTranscriptIssueID = issueID
        defer {
            if fetchingTranscriptIssueID == issueID {
                fetchingTranscriptIssueID = nil
            }
        }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            req.setValue("YuyuePodcast/1.0", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: req)
            guard !Task.isCancelled, !data.isEmpty else { return }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) { return }
            let count = try core.podcastImportSubtitleBytes(
                issueId: issueID,
                bytes: data,
                fileNameOrMime: mime.isEmpty ? url.lastPathComponent : mime
            )
            guard count > 0 else { return }
            autoTranscribeSkippedIDs.insert(issueID)
            cancelTranscription(for: issueID)
            transcripts[issueID] = core.podcastTranscript(issueId: issueID)
            highlightIDs.removeValue(forKey: issueID)
            reload()
            lastNotice = String(localized: "已载入节目字幕（共 \(count) 句）")
        } catch {
            guard !Task.isCancelled else { return }
            Self.logger.error("fetchRemoteTranscript failed: \(error.localizedDescription)")
        }
    }

    func cancelTranscription(for issueID: String) {
        guard isTranscribingIssueID == issueID else { return }
        cancelTranscription()
    }

    func cancelTranscription() {
        if let activeID = isTranscribingIssueID {
            autoTranscribeSkippedIDs.insert(activeID)
        }
        transcribeTask?.cancel()
        transcribeTask = nil
        isTranscribingIssueID = nil
        transcribeStatus = nil
    }

    private func ensureLocalAudioURL(for issue: PodcastIssue) async throws -> URL {
        if let local = issue.localAudioPath, !local.isEmpty, FileManager.default.fileExists(atPath: local) {
            return URL(filePath: local)
        }
        guard let remoteStr = issue.audioUrl, let remoteURL = URL(string: remoteStr) else {
            throw NSError(
                domain: "YuyuePodcast",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "这期节目没有可用的音频文件或直链")]
            )
        }
        let cacheDir = dataDir.appending(path: "podcast_hub/cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let ext = remoteURL.pathExtension.isEmpty ? "mp3" : remoteURL.pathExtension.lowercased()
        let dest = cacheDir.appending(path: "\(issue.id).\(ext)")
        if FileManager.default.fileExists(atPath: dest.path(percentEncoded: false)),
           let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path(percentEncoded: false)),
           let size = attrs[.size] as? Int64, size > 1024 {
            return dest
        }
        transcribeStatus = String(localized: "正在缓存单集音频以便本机识别…")
        var req = URLRequest(url: remoteURL)
        req.timeoutInterval = 180
        req.setValue("YuyuePodcast/1.0", forHTTPHeaderField: "User-Agent")
        let (tmpURL, resp) = try await URLSession.shared.download(for: req)
        try Task.checkCancellation()
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(
                domain: "YuyuePodcast",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "音频缓存失败（HTTP \(http.statusCode)）")]
            )
        }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmpURL, to: dest)
        downloadedCacheRevision &+= 1
        return dest
    }

    // MARK: - Offline Audio Cache & LRC Export (#208)

    var audioCacheDir: URL {
        dataDir.appending(path: "podcast_hub/cache", directoryHint: .isDirectory)
    }

    /// Returns the locally cached offline audio file under `podcast_hub/cache/<issue_id>.<ext>`, if present.
    func downloadedAudioURL(for issueID: String) -> URL? {
        _ = downloadedCacheRevision
        let fm = FileManager.default
        let dir = audioCacheDir
        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else {
            return nil
        }
        let prefix = "\(issueID)."
        for url in entries {
            let name = url.lastPathComponent
            guard name.hasPrefix(prefix), !name.hasSuffix(".part") else { continue }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > 1024 {
                return url
            }
        }
        return nil
    }

    func isAudioDownloaded(for issue: PodcastIssue) -> Bool {
        if let local = issue.localAudioPath, !local.isEmpty, FileManager.default.fileExists(atPath: local) {
            return true
        }
        return downloadedAudioURL(for: issue.id) != nil
    }

    func canRemoveDownloadedAudio(for issueID: String) -> Bool {
        downloadedAudioURL(for: issueID) != nil
    }

    /// Explicitly downloads a remote podcast episode's audio into `podcast_hub/cache/<issue_id>.<ext>` with progress reporting.
    @discardableResult
    func downloadEpisodeAudio(_ issue: PodcastIssue) async throws -> URL {
        if let cached = downloadedAudioURL(for: issue.id) {
            return cached
        }
        if let existing = audioDownloadTasks[issue.id] {
            return try await existing.value
        }
        guard let remoteStr = issue.audioUrl, let remoteURL = URL(string: remoteStr) else {
            throw NSError(
                domain: "YuyuePodcast",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "这期节目没有可用的音频文件或直链")]
            )
        }
        let cacheDir = audioCacheDir
        let rawExt = remoteURL.pathExtension.lowercased()
        let ext = (rawExt.isEmpty || rawExt.count > 5) ? "mp3" : rawExt
        let dest = cacheDir.appending(path: "\(issue.id).\(ext)")
        let partURL = cacheDir.appending(path: "\(issue.id).\(ext).part")
        let issueID = issue.id

        downloadingAudioIDs.insert(issueID)
        audioDownloadProgress[issueID] = 0

        let reportProgress: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor [weak self] in
                self?.audioDownloadProgress[issueID] = fraction
            }
        }
        let finishCleanup: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                self?.downloadingAudioIDs.remove(issueID)
                self?.audioDownloadProgress.removeValue(forKey: issueID)
                self?.audioDownloadTasks.removeValue(forKey: issueID)
            }
        }
        let markUpdated: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                self?.downloadedCacheRevision &+= 1
            }
        }
        let task = Task<URL, Error> {
            defer { finishCleanup() }
            let url = try await Self.streamDownloadAudio(
                from: remoteURL,
                to: dest,
                partURL: partURL,
                cacheDir: cacheDir,
                onProgress: reportProgress
            )
            markUpdated()
            return url
        }
        audioDownloadTasks[issueID] = task
        return try await task.value
    }

    @concurrent nonisolated private static func streamDownloadAudio(
        from remoteURL: URL,
        to dest: URL,
        partURL: URL,
        cacheDir: URL,
        onProgress: @Sendable (Double) -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        var req = URLRequest(url: remoteURL)
        req.timeoutInterval = 300
        req.setValue("YuyuePodcast/1.0", forHTTPHeaderField: "User-Agent")
        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        if let http = resp as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
            throw NSError(
                domain: "YuyuePodcast",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "音频下载失败（HTTP \(http.statusCode)）")]
            )
        }
        let expected = resp.expectedContentLength
        try? fm.removeItem(at: partURL)
        fm.createFile(atPath: partURL.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: partURL)
        var chunk = Data()
        chunk.reserveCapacity(65_536)
        var received: Int64 = 0
        var lastReported: Double = -1
        do {
            for try await byte in bytes {
                try Task.checkCancellation()
                chunk.append(byte)
                if chunk.count >= 65_536 {
                    try handle.write(contentsOf: chunk)
                    received += Int64(chunk.count)
                    chunk.removeAll(keepingCapacity: true)
                    if expected > 0 {
                        let frac = min(1.0, Double(received) / Double(expected))
                        if frac - lastReported >= 0.02 {
                            lastReported = frac
                            onProgress(frac)
                        }
                    }
                }
            }
            if !chunk.isEmpty {
                try handle.write(contentsOf: chunk)
                received += Int64(chunk.count)
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? fm.removeItem(at: partURL)
            throw error
        }
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: partURL, to: dest)
        onProgress(1.0)
        return dest
    }

    func removeDownloadedAudio(_ issueID: String) {
        audioDownloadTasks[issueID]?.cancel()
        audioDownloadTasks.removeValue(forKey: issueID)
        downloadingAudioIDs.remove(issueID)
        audioDownloadProgress.removeValue(forKey: issueID)
        let fm = FileManager.default
        let dir = audioCacheDir
        if let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            let prefix = "\(issueID)."
            for url in entries where url.lastPathComponent.hasPrefix(prefix) {
                try? fm.removeItem(at: url)
            }
        }
        downloadedCacheRevision &+= 1
    }

    /// Non-mutating check whether an episode has a saved transcript (safe to call inside SwiftUI `body`).
    func hasSavedTranscript(for issueID: String) -> Bool {
        if let cached = transcripts[issueID] {
            return !cached.isEmpty
        }
        return !core.podcastTranscript(issueId: issueID).isEmpty
    }

    static func managedEpisodesSummary(_ episodes: [DownloadedEpisode]) -> String {
        let audioEpisodes = episodes.filter(\.hasOfflineAudio)
        let subCount = episodes.filter(\.hasTranscript).count
        let totalBytes = audioEpisodes.reduce(Int64(0)) { $0 + $1.fileSize }
        let sizeStr = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        if !audioEpisodes.isEmpty && subCount > 0 {
            return String(localized: "已下载 \(audioEpisodes.count) 期（\(sizeStr)）· 字幕 \(subCount) 期")
        }
        if !audioEpisodes.isEmpty {
            return String(localized: "已下载 \(audioEpisodes.count) 期（\(sizeStr)）")
        }
        if subCount > 0 {
            return String(localized: "字幕 \(subCount) 期")
        }
        return String(localized: "暂无已下载音频或转写字幕")
    }

    func listDownloadedEpisodes() -> [DownloadedEpisode] {
        _ = downloadedCacheRevision
        _ = transcripts.count
        _ = deskIssues.count
        _ = newsstandIssues.count
        _ = archiveIssues.count
        let fm = FileManager.default
        let dir = audioCacheDir
        var byID: [String: DownloadedEpisode] = [:]

        // 1. Offline cached audio files in `podcast_hub/cache/`.
        if let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in entries {
                let name = url.lastPathComponent
                guard !name.hasSuffix(".part") else { continue }
                let issueID = url.deletingPathExtension().lastPathComponent
                guard !issueID.isEmpty else { continue }
                let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let size = Int64(vals?.fileSize ?? 0)
                guard size > 1024 else { continue }
                let iss = issue(issueID)
                let hasRemote = iss?.audioUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                let hasSub = hasSavedTranscript(for: issueID)
                byID[issueID] = DownloadedEpisode(
                    issueID: issueID,
                    title: iss?.title ?? issueID,
                    showTitle: iss?.showTitle ?? String(localized: "播客"),
                    url: url,
                    isCachedAudio: true,
                    fileSize: size,
                    modifiedAt: vals?.contentModificationDate ?? .distantPast,
                    hasRemoteAudio: hasRemote,
                    hasTranscript: hasSub,
                    issue: iss
                )
            }
        }

        // 2. Union with episodes that have a local imported audio file OR a saved transcript (even without downloaded audio).
        for iss in allIssues where byID[iss.id] == nil {
            var localURL: URL? = nil
            var localSize: Int64 = 0
            var localMTime: Date? = nil
            if let localPath = iss.localAudioPath, !localPath.isEmpty {
                let candidate = URL(filePath: localPath)
                if let vals = try? candidate.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                   let size = vals.fileSize, size > 1024 {
                    localURL = candidate
                    localSize = Int64(size)
                    localMTime = vals.contentModificationDate
                }
            }
            let hasSub = hasSavedTranscript(for: iss.id)
            guard localURL != nil || hasSub else { continue }
            let hasRemote = iss.audioUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            let fallbackTsMs = max(iss.lastPlayedAt ?? 0, max(iss.addedAt, iss.publishedAt))
            let modified = localMTime ?? (fallbackTsMs > 0 ? Date(timeIntervalSince1970: Double(fallbackTsMs) / 1000.0) : .distantPast)
            byID[iss.id] = DownloadedEpisode(
                issueID: iss.id,
                title: iss.title,
                showTitle: iss.showTitle.isEmpty ? String(localized: "播客") : iss.showTitle,
                url: localURL,
                isCachedAudio: false,
                fileSize: localSize,
                modifiedAt: modified,
                hasRemoteAudio: hasRemote,
                hasTranscript: hasSub,
                issue: iss
            )
        }

        // 3. Include any cached in-memory transcript whose issue isn't currently in desk/newsstand/archive.
        for (issueID, sents) in transcripts where !sents.isEmpty && byID[issueID] == nil {
            let iss = issue(issueID)
            let hasRemote = iss?.audioUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            let fallbackTsMs = max(iss?.lastPlayedAt ?? 0, max(iss?.addedAt ?? 0, iss?.publishedAt ?? 0))
            let modified = fallbackTsMs > 0 ? Date(timeIntervalSince1970: Double(fallbackTsMs) / 1000.0) : .distantPast
            byID[issueID] = DownloadedEpisode(
                issueID: issueID,
                title: iss?.title ?? issueID,
                showTitle: iss?.showTitle ?? String(localized: "播客"),
                url: nil,
                isCachedAudio: false,
                fileSize: 0,
                modifiedAt: modified,
                hasRemoteAudio: hasRemote,
                hasTranscript: true,
                issue: iss
            )
        }

        return byID.values.sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
            return lhs.title < rhs.title
        }
    }

    func exportEpisodeLRC(
        issueID: String,
        includeSpeaker: Bool = true,
        includeTranslation: Bool = true,
        enhanced: Bool = false
    ) throws -> String {
        try core.podcastExportLrc(
            issueId: issueID,
            includeSpeaker: includeSpeaker,
            includeTranslation: includeTranslation,
            enhanced: enhanced
        )
    }

    /// Ensures the episode has a local audio file ready for export (using local file, cache, or downloading).
    func localAudioFileForExport(issue: PodcastIssue) async throws -> URL {
        if let local = issue.localAudioPath, !local.isEmpty, FileManager.default.fileExists(atPath: local) {
            return URL(filePath: local)
        }
        if let cached = downloadedAudioURL(for: issue.id) {
            return cached
        }
        return try await downloadEpisodeAudio(issue)
    }

    /// Stages audio and/or LRC files into a clean temporary directory with sanitized filenames for export/sharing.
    func stageExportFiles(issue: PodcastIssue, includeAudio: Bool, includeLRC: Bool) async throws -> [URL] {
        let localAudio = includeAudio ? try await localAudioFileForExport(issue: issue) : nil
        return try stageExportFiles(
            issueID: issue.id,
            title: issue.title,
            localAudioURL: localAudio,
            includeAudio: includeAudio,
            includeLRC: includeLRC
        )
    }

    func stageExportFiles(
        issueID: String,
        title: String,
        localAudioURL: URL?,
        includeAudio: Bool,
        includeLRC: Bool
    ) throws -> [URL] {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(path: "yuyue-podcast-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let base = ChapterAudioExporter.sanitize(title).isEmpty ? issueID : ChapterAudioExporter.sanitize(title)
        var urls: [URL] = []
        if includeAudio, let src = localAudioURL {
            let ext = src.pathExtension.isEmpty ? "mp3" : src.pathExtension
            let dest = staging.appending(path: "\(base).\(ext)")
            try? fm.removeItem(at: dest)
            try fm.copyItem(at: src, to: dest)
            urls.append(dest)
        }
        if includeLRC {
            let lrc = try exportEpisodeLRC(issueID: issueID)
            let dest = staging.appending(path: "\(base).lrc")
            try Data(lrc.utf8).write(to: dest, options: .atomic)
            urls.append(dest)
        }
        return urls
    }

    /// On-device word-timestamped subtitle generation using Yuyue's `Transcriber`
    /// (`SpeechTranscriber` on macOS 26/iOS 26+, or 50s-chunked `SFSpeechRecognizer` on macOS 15/iOS 18).
    /// Supports both local audio files and remote RSS/single-import episodes (auto-cached first).
    func startTranscription(
        issueID: String,
        automatic: Bool = false,
        systemSpeech: @escaping @Sendable (URL, AudioSpan, String, Bool) async -> AudiobookResult = { url, span, lang, allowPrompt in
            await Transcriber.words(url: url, spans: [span], lang: lang, offset: 0,
                                    punctuated: true, allowPrompt: allowPrompt, allowCohere: false)
        }
    ) -> Task<Void, Never>? {
        guard !Task.isCancelled, let iss = issue(issueID) else { return nil }
        if !automatic {
            autoTranscribeSkippedIDs.remove(issueID)
            if let otherID = isTranscribingIssueID, otherID != issueID {
                cancelTranscription()
            }
        }
        guard isTranscribingIssueID == nil else { return nil }
        isTranscribingIssueID = issueID
        transcribeStatus = automatic
            ? String(localized: "正在自动准备字幕…")
            : String(localized: "正在准备音频…")

        let task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            var usedOfflineModel = false
            defer {
                // A cancelled task may finish after a retry for the very same episode.
                if !Task.isCancelled, self.isTranscribingIssueID == issueID {
                    self.isTranscribingIssueID = nil
                    self.transcribeStatus = nil
                    self.transcribeTask = nil
                }
                if usedOfflineModel, self.transcribeTask == nil { CohereListener.releaseIdleSessions() }
            }
            do {
                let audioURL = try await self.ensureLocalAudioURL(for: iss)
                try Task.checkCancellation()

                let asset = AVURLAsset(url: audioURL)
                let assetDur = (try? await asset.load(.duration))?.seconds ?? Double(iss.durationSec)
                try Task.checkCancellation()
                let totalSec = max(1.0, assetDur.isFinite ? assetDur : Double(max(1, iss.durationSec)))
                let lang = CohereListener.normalizeRequestLanguage(iss.language)

                if !automatic, CohereListener.enginePref == .cohere,
                   CohereListener.runtimeAvailable(),
                   CohereListener.supportsLanguage(lang),
                   !CohereListener.installed(self.dataDir) {
                    self.transcribeStatus = String(localized: "正在准备 Cohere 2.0 离线识别模型…")
                    try await CohereListener.ensure(self.dataDir) { [weak self] frac in
                        let pct = Int((frac * 100.0).rounded())
                        Task { @MainActor [weak self] in
                            guard let self, self.isTranscribingIssueID == issueID else { return }
                            self.transcribeStatus = String(localized: "正在下载离线识别模型 · \(pct)%…")
                        }
                    }
                    try Task.checkCancellation()
                }

                AirTraffic.trackAudioFeatureUsed(kind: "podcast_transcribe")
                self.transcribeStatus = String(localized: "正在本机识别首屏字幕…")

                // Focus-first progressive slicing: transcribe a fast 30s window around the user's
                // current playback position first (first screen appears in ~3-5s), then continue
                // forward in 60s chunks and wrap around to [0, focusAnchor).
                let rawFocus = (self.activeIssueID == issueID ? self.currentTime : iss.positionSec)
                let focusAnchor = max(0.0, min(max(0.0, totalSec - 15.0), floor(rawFocus / 15.0) * 15.0))
                let firstSpan = 30.0
                let laterSpan = 60.0
                var slices: [(Double, Double)] = []
                let firstEnd = min(totalSec, focusAnchor + firstSpan)
                if firstEnd > focusAnchor + 0.05 {
                    slices.append((focusAnchor, firstEnd))
                }
                var cursor = firstEnd
                while cursor < totalSec - 0.05 {
                    let end = min(totalSec, cursor + laterSpan)
                    slices.append((cursor, end))
                    cursor = end
                }
                cursor = 0.0
                while cursor < focusAnchor - 0.05 {
                    let end = min(focusAnchor, cursor + laterSpan)
                    slices.append((cursor, end))
                    cursor = end
                }

                let useCohereDetailed = CohereListener.shouldUse(dataDir: self.dataDir, lang: lang)
                let runDiarize = CohereListener.diarizeEnabled && CohereListener.diarizeInstalled(self.dataDir) && CohereListener.runtimeAvailable()
                usedOfflineModel = useCohereDetailed || runDiarize
                let hadExistingTranscript = !self.core.podcastTranscript(issueId: issueID).isEmpty
                let speakerFallback = iss.showTitle.isEmpty ? nil : iss.showTitle
                let speakerPrefix = String(localized: "说话人")
                var detectedLang: String? = nil
                var doneSeconds = 0.0
                var totalSentences = 0

                for (idx, (sliceStart, sliceEnd)) in slices.enumerated() {
                    try Task.checkCancellation()
                    let pct = Int(((doneSeconds / totalSec) * 100.0).rounded())
                    if idx > 0 {
                        self.transcribeStatus = String(localized: "边听边转 · \(pct)%…")
                    }

                    var recognized: [HeardWord]?
                    if useCohereDetailed {
                        do {
                            let detailed = try await CohereListener.transcribeFileDetailed(
                                self.dataDir,
                                url: audioURL,
                                spans: [AudioSpan(t0: sliceStart, t1: sliceEnd)],
                                lang: lang,
                                punctuated: true,
                                offset: 0,
                                vadSplit: true
                            )
                            recognized = detailed.words
                            if detectedLang == nil, let det = detailed.detectedLanguage, !det.isEmpty {
                                detectedLang = det
                            }
                        } catch is CancellationError {
                            return
                        } catch let AsrError.Failed(kind, _) where kind == .aborted {
                            return
                        } catch {
                            // A backend can fail when first opened. Fall back once to Apple Speech.
                        }
                    }
                    let chunkWords: [HeardWord]
                    if let recognized {
                        chunkWords = recognized
                    } else {
                        try Task.checkCancellation()
                        let res = await systemSpeech(audioURL, AudioSpan(t0: sliceStart, t1: sliceEnd), lang, !automatic)
                        switch res {
                        case .transcribe(let w): chunkWords = w
                        case .failed(let reason):
                            // Never overwrite existing subtitles with a failed recognition.
                            throw NSError(domain: "YuyuePodcast", code: 2, userInfo: [NSLocalizedDescriptionKey: reason])
                        default: return
                        }
                    }

                    try Task.checkCancellation()
                    doneSeconds += max(0.0, sliceEnd - sliceStart)
                    let effectiveLang = detectedLang ?? (lang == "auto" ? iss.language : lang)
                    let chunkSentences: [MagazineSentence] = chunkWords.isEmpty
                        ? []
                        : podcastSentencesFromWords(
                            words: chunkWords,
                            defaultSpeaker: speakerFallback,
                            language: effectiveLang
                        )
                    if !chunkSentences.isEmpty || hadExistingTranscript {
                        let merged: [MagazineSentence]
                        if slices.count == 1 && detectedLang == nil && !chunkSentences.isEmpty {
                            try self.core.podcastSetTranscript(
                                issueId: issueID,
                                sentences: chunkSentences,
                                fidelity: .l2Magazine
                            )
                            merged = self.core.podcastTranscript(issueId: issueID)
                        } else {
                            merged = try self.core.podcastMergeTranscriptChunk(
                                issueId: issueID,
                                rangeStartSec: sliceStart,
                                rangeEndSec: sliceEnd,
                                chunkSentences: chunkSentences,
                                detectedLanguage: detectedLang,
                                fidelity: .l2Magazine
                            )
                        }
                        totalSentences = merged.count
                        self.transcripts[issueID] = merged
                        self.highlightIDs.removeValue(forKey: issueID)
                        self.reload()
                    }
                }

                try Task.checkCancellation()
                if runDiarize && totalSentences > 0 {
                    self.transcribeStatus = String(localized: "正在识别全集说话人…")
                    if let turns = try? await CohereListener.diarizeFile(self.dataDir, url: audioURL, from: 0, to: totalSec),
                       !turns.isEmpty {
                        try Task.checkCancellation()
                        let current = self.core.podcastTranscript(issueId: issueID)
                        if !current.isEmpty {
                            let assigned = podcastAssignSpeakers(
                                sentences: current,
                                turns: turns,
                                speakerPrefix: speakerPrefix
                            )
                            try self.core.podcastSetTranscript(
                                issueId: issueID,
                                sentences: assigned,
                                fidelity: .l2Magazine
                            )
                            let updated = self.core.podcastTranscript(issueId: issueID)
                            totalSentences = updated.count
                            self.transcripts[issueID] = updated
                            self.highlightIDs.removeValue(forKey: issueID)
                            self.reload()
                        }
                    }
                }

                try Task.checkCancellation()
                guard totalSentences > 0 else {
                    if self.isTranscribingIssueID == issueID {
                        self.lastNotice = String(localized: "未能识别出有效语音，请检查语音识别权限或换一段清晰音频")
                    }
                    return
                }
                if self.isTranscribingIssueID == issueID {
                    self.lastNotice = String(localized: "已生成逐字字幕（共 \(totalSentences) 句）")
                }
            } catch is CancellationError {
                if !Task.isCancelled, self.isTranscribingIssueID == issueID {
                    self.lastNotice = String(localized: "已取消生成字幕")
                }
            } catch {
                guard !Task.isCancelled else { return }
                Self.logger.error("transcribeOnDevice failed: \(error.localizedDescription)")
                if self.isTranscribingIssueID == issueID {
                    self.lastNotice = Library.userMessage(for: error, fallback: String(localized: "本机生成字幕失败，请稍后重试"))
                }
            }
        }
        transcribeTask = task
        return task
    }

    // MARK: Private Studio ("书房电台") Generation

    /// Generates a Private Studio episode using strictly non-spoiler materials from Rust core,
    /// calling the configured Companion LLM when available and falling back gracefully offline.
    @discardableResult
    func generateStudioEpisode(
        kind: StudioKind,
        bookIDs: [String],
        minutes: UInt32,
        topic: String?,
        noSpoiler: Bool = true,
        voiceStyle: String? = nil
    ) async -> PodcastIssue? {
        guard !isGeneratingStudio else { return nil }
        if let voiceStyle, !voiceStyle.isEmpty {
            studioVoiceStyle = voiceStyle
        }
        isGeneratingStudio = true
        studioStatus = noSpoiler
            ? String(localized: "正在按当前阅读进度整理素材（防剧透锁已开启）…")
            : String(localized: "正在整理全书素材与划线…")
        defer {
            isGeneratingStudio = false
            studioStatus = nil
        }

        do {
            let brief = try core.buildStudioBrief(kind: kind, bookIds: bookIDs, minutes: minutes, topic: topic)
            var rawAnswer = ""
            let cfg = CompanionConfig.current
            if cfg.isReady {
                studioStatus = String(localized: "正在编排双人对谈与原文出处…")
                var sysPrompt = noSpoiler
                    ? brief.systemPrompt
                    : brief.systemPrompt + "\n用户已手动关闭防剧透锁，可自由延伸探讨全书主题与后文脉络。"
                if studioVoiceStyle == "studio-solo-zh" {
                    sysPrompt += "\n本期采用单人沉静导读形式。"
                } else if studioVoiceStyle == "studio-duo-en" {
                    sysPrompt += "\nTwo hosts having a natural conversational English discussion."
                }
                if let reply = try? await Companion.answer(cfg, system: sysPrompt, prompt: brief.userPrompt, maxTokens: 2048, source: .podcast) {
                    rawAnswer = reply
                }
            }
            let draft = core.finalizeStudioScript(brief: brief, rawJson: rawAnswer)
            let lang = (kind == .vocabRadio || studioVoiceStyle == "studio-duo-en") ? "en" : "zh-Hans"
            let issue = try core.podcastSaveStudioIssue(kind: kind, draft: draft, bookIds: bookIDs, language: lang)
            transcripts[issue.id] = draft.sentences
            reload()
            AirTraffic.trackAudioFeatureUsed(kind: "podcast_added")
            start(issue, from: 0)
            return issue
        } catch {
            Self.logger.error("studio generation failed: \(error.localizedDescription)")
            lastNotice = Library.userMessage(for: error, fallback: String(localized: "播客生成失败，请稍后重试"))
            return nil
        }
    }

    // MARK: Playback Control

    func selectAndPlay(_ issue: PodcastIssue) {
        if activeIssueID == issue.id {
            togglePlay()
            return
        }
        start(issue, from: issue.positionSec)
    }

    func start(_ issue: PodcastIssue, from seconds: Double? = nil) {
        stopAudioOnly()
        claimRemote()
        activeIssueID = issue.id
        volumeCache[issue.id] = volumeState(for: issue.id)
        sentencePlayState = .playing
        AirTraffic.trackAudioFeatureUsed(kind: "podcast_play")
        let startAt = seconds ?? issue.positionSec
        currentTime = max(0, startAt)
        duration = Double(issue.durationSec)
        updateActiveSentence()
        if stepMode {
            followSentenceID = activeSentenceID
        }

        if !shouldPlayTranslatedScript(for: issue), let url = resolvedAudioURL(for: issue) {
            playAVPlayer(url: url, from: startAt, issue: issue)
        } else {
            playStudioScript(issueID: issue.id, from: startAt)
        }
    }

    func togglePlay() {
        guard let issue = activeIssue else { return }
        if stepMode, activeIssueID == issue.id {
            handleStepControl(.playPause, for: issue)
            return
        }
        if isPlaying {
            pause()
        } else {
            resumeOrStart(issue)
        }
    }

    func pause(asEndOfSentence: Bool = false) {
        isPlaying = false
        sentencePlayState = asEndOfSentence ? .pausedAtEnd : .pausedMid
        avPlayer?.pause()
        studioSpeechTask?.cancel()
        studioSpeechTask = nil
        _pcmPlayer?.stop()
        studioDelegate?.cancelActive()
        studioSynth?.stopSpeaking(at: .immediate)
        savePlaybackProgress(force: true)
        if let issue = activeIssue { updateNowPlaying(issue) }
    }

    func stop() {
        pause()
        stopAudioOnly()
        releaseRemote()
        activeIssueID = nil
        sentencePlayState = .stopped
        CaptionEngine.shared.endPlayback(source: .podcast)
    }

    func skip(by delta: Double) {
        let target = max(0, min(duration > 0 ? duration : currentTime + 3600, currentTime + delta))
        seek(to: target)
    }

    func seek(to seconds: Double) {
        let clamped = max(0, duration > 0 ? min(duration, seconds) : seconds)
        currentTime = clamped
        updateActiveSentence()
        if let avPlayer {
            let cm = CMTime(seconds: clamped, preferredTimescale: 600)
            avPlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        } else if isPlaying, let id = activeIssueID {
            playStudioScript(issueID: id, from: clamped)
        }
        savePlaybackProgress(force: true)
        if let issue = activeIssue { updateNowPlaying(issue) }
    }

    func jump(to sentence: MagazineSentence, at time: Double? = nil, in issue: PodcastIssue? = nil) {
        let targetTime = max(sentence.t0, min(sentence.t1, time ?? sentence.t0))
        if let issue, activeIssueID != issue.id {
            followSentenceID = stepMode ? sentence.id : nil
            start(issue, from: targetTime)
            activeSentenceID = sentence.id
            return
        }
        followSentenceID = stepMode ? sentence.id : nil
        seek(to: targetTime)
        activeSentenceID = sentence.id
        if !isPlaying, let active = issue ?? activeIssue {
            start(active, from: targetTime)
        }
    }

    func setDucking(_ duck: Bool) {
        isDucked = duck
        // -24 dB ≈ 0.065 linear gain scaled against the episode's independent volume.
        applyPlaybackVolume()
        if duck && studioSynth?.isSpeaking == true {
            studioSynth?.pauseSpeaking(at: .word)
        }
    }

    /// Ends a cut-in Q&A session and rewinds 3 seconds so the listener lands cleanly back in context.
    func resumeAfterInterrupt() {
        stopVoiceInterrupt(cancel: true)
        stopSpeakingInterruptAnswer()
        setDucking(false)
        let target = max(0, currentTime - 3.0)
        seek(to: target)
        if !isPlaying, let issue = activeIssue {
            if avPlayer != nil, !shouldPlayTranslatedScript(for: issue) {
                claimRemote()
                avPlayer?.playImmediately(atRate: rate)
                isPlaying = true
                updateNowPlaying(issue)
            } else {
                start(issue, from: target)
            }
        }
    }

    // MARK: Live On-Device Voice Interject ("语音插话")

    /// Starts live on-device microphone capture + real-time speech-to-text for hands-free cut-in Q&A.
    /// Runs all CoreAudio / Bluetooth HFP engine setup off the main actor so the UI never freezes.
    @discardableResult
    func startVoiceInterrupt(
        language: String = "auto",
        onTranscript: @escaping @MainActor (String) -> Void
    ) async -> Bool {
        if isStartingVoiceInterrupt { return false }
        stopVoiceInterrupt(cancel: true)
        stopSpeakingInterruptAnswer()
        if isPlaying { pause() }
        interruptVoiceHint = nil

        voiceSessionToken &+= 1
        let token = voiceSessionToken
        isStartingVoiceInterrupt = true
        defer {
            if self.voiceSessionToken == token {
                self.isStartingVoiceInterrupt = false
            }
        }

        let micAllowed = await AVAudioApplication.requestRecordPermission()
        guard token == voiceSessionToken else { return false }
        guard micAllowed else {
            #if os(macOS)
            interruptVoiceHint = String(localized: "未开启麦克风权限，可在「系统设置」中开启，或直接打字提问")
            #else
            interruptVoiceHint = String(localized: "未开启麦克风权限，可在「设置」中开启，或直接打字提问")
            #endif
            return false
        }

        let speechAuth = await Self.requestSpeechAuthorization()
        guard token == voiceSessionToken else { return false }
        if speechAuth == .authorized {
            let capture = PodcastVoiceCapture()
            let ok = await capture.startAsync(
                localeID: language,
                onPartial: { [weak self] text in
                    Task { @MainActor in
                        guard let self, self.isListeningInterrupt, self.voiceSessionToken == token else { return }
                        onTranscript(text)
                    }
                },
                onLevel: { [weak self] level in
                    Task { @MainActor in
                        guard let self, self.isListeningInterrupt, self.voiceSessionToken == token else { return }
                        self.interruptVoiceLevel = level
                    }
                },
                onError: { [weak self] message in
                    Task { @MainActor in
                        guard let self, self.voiceSessionToken == token else { return }
                        self.stopVoiceInterrupt(cancel: true)
                        if !message.isEmpty {
                            self.interruptVoiceHint = message
                        }
                    }
                }
            )
            guard token == voiceSessionToken else {
                capture.stopAsync()
                return false
            }
            if ok {
                voiceCapture = capture
                isListeningInterrupt = true
                interruptVoiceLevel = 0.14
                return true
            }
        }

        // Offline Cohere Clean-mode fallback when Apple Speech permission or service is unavailable.
        let cohereLang = CohereListener.normalizeRequestLanguage(language)
        if CohereListener.shouldUse(dataDir: dataDir, lang: cohereLang) {
            let rec = SampleRecorder()
            if await rec.startAsync() {
                guard token == voiceSessionToken else {
                    await rec.discardAsync()
                    return false
                }
                offlineVoiceRecorder = rec
                offlineVoiceLang = cohereLang
                offlineVoiceCallback = onTranscript
                isListeningInterrupt = true
                interruptVoiceLevel = 0.14
                interruptVoiceHint = String(localized: "离线录音中，再点麦克风结束并转文字…")
                offlineVoiceMeterTask = Task { @MainActor [weak self, weak rec] in
                    while let self, let rec, self.isListeningInterrupt, rec.recording {
                        self.interruptVoiceLevel = CGFloat(min(1, max(0.08, (rec.levels.last ?? 0.12) * 1.4)))
                        try? await Task.sleep(for: .milliseconds(80))
                    }
                }
                return true
            }
        }

        interruptVoiceHint = speechAuth != .authorized
            ? String(localized: "未开启语音识别权限，可下载离线 Cohere 模型或直接打字提问")
            : String(localized: "当前设备语音听写暂不可用，可直接打字提问")
        return false
    }

    /// Stops voice cut-in capture. When `cancel` is true (dismissing bar, leaving page, or
    /// restarting), any offline recording is discarded without transcribing; when false (user
    /// tapped stop), offline audio is transcribed via Cohere and delivered to the callback.
    func stopVoiceInterrupt(cancel: Bool = true) {
        voiceSessionToken &+= 1
        let stopToken = voiceSessionToken
        isStartingVoiceInterrupt = false
        let cap = voiceCapture
        voiceCapture = nil
        cap?.stopAsync()
        offlineVoiceMeterTask?.cancel()
        offlineVoiceMeterTask = nil
        if let rec = offlineVoiceRecorder {
            offlineVoiceRecorder = nil
            let lang = offlineVoiceLang
            let cb = offlineVoiceCallback
            offlineVoiceCallback = nil
            isListeningInterrupt = false
            interruptVoiceLevel = 0
            if cancel {
                interruptVoiceHint = nil
                Task { await rec.discardAsync() }
                return
            }
            let dataDir = self.dataDir
            interruptVoiceHint = String(localized: "正在离线整理语音…")
            Task { @MainActor [weak self] in
                guard let wav = await rec.stopAsync() else {
                    if self?.voiceSessionToken == stopToken {
                        self?.interruptVoiceHint = nil
                    }
                    return
                }
                defer {
                    try? FileManager.default.removeItem(at: wav)
                }
                guard let self, self.voiceSessionToken == stopToken else { return }
                let decoded = await Task.detached(priority: .userInitiated) {
                    ClonedVoices.decodeAudioFile(wav)
                }.value
                guard self.voiceSessionToken == stopToken else { return }
                guard let decoded else {
                    self.interruptVoiceHint = String(localized: "未采集到清晰人声")
                    return
                }
                if let res = try? await CohereListener.transcribeBuffer(
                    dataDir,
                    samples: decoded.samples,
                    sampleRate: decoded.rate,
                    lang: lang,
                    styleOverride: .clean,
                    wordTimestamps: false,
                    vadSplit: true
                ) {
                    guard self.voiceSessionToken == stopToken else { return }
                    let text = res.words.map(\.text).joined(separator: (res.detectedLanguage == "zh" || res.detectedLanguage == "ja") ? "" : " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        self.interruptVoiceHint = nil
                        cb?(text)
                        return
                    }
                }
                if self.voiceSessionToken == stopToken {
                    self.interruptVoiceHint = String(localized: "没听清刚才那句，再试一次或打字提问")
                }
            }
            return
        }
        isListeningInterrupt = false
        interruptVoiceLevel = 0
        if cancel {
            interruptVoiceHint = nil
        }
    }

    func speakInterruptAnswer(_ text: String, language: String = "zh-CN") {
        stopSpeakingInterruptAnswer()
        isSpeakingInterruptReply = true
        Task { [weak self] in
            guard let self else { return }
            if let voice = self.resolveStudioVoices(for: language).primary,
               let speech = try? await voice.render(text, language: language),
               !Task.isCancelled, self.isSpeakingInterruptReply {
                AirTraffic.trackTtsStarted(engine: AirTraffic.ttsEngine(for: voice), surface: "podcast")
                await self.pcmPlayer.play(speech, rate: 1.0, volume: BookPlaybackGain(linearVolume: 1, boostGain: 1))
                self.isSpeakingInterruptReply = false
                return
            }
            guard !Task.isCancelled, self.isSpeakingInterruptReply else { return }
            AirTraffic.trackTtsStarted(engine: "system", surface: "podcast")
            let synth = self.replySynth ?? AVSpeechSynthesizer()
            self.replySynth = synth
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = Self.distinctSystemVoices(for: language).primary
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
            synth.speak(utterance)
            while self.isSpeakingInterruptReply {
                try? await Task.sleep(for: .milliseconds(250))
                if self.replySynth?.isSpeaking != true {
                    self.isSpeakingInterruptReply = false
                    break
                }
            }
        }
    }

    func stopSpeakingInterruptAnswer() {
        _pcmPlayer?.stop()
        replySynth?.stopSpeaking(at: .immediate)
        isSpeakingInterruptReply = false
    }

    /// Plays an authentic preview for a voice card in the Podcast Voices drawer (`试听`),
    /// using Yuyue's real `CardVoice` / `ClonedVoice` when installed and distinct system voices otherwise.
    func auditionVoiceCard(id: String, text: String, language: String = "zh-CN") async {
        Voices.stopPreview()
        replySynth?.stopSpeaking(at: .immediate)
        _pcmPlayer?.stop()
        if isPlaying { pause() }

        let targetVoice: (any Voice)? = {
            if id.hasPrefix("clone-") {
                let rawID = String(id.dropFirst("clone-".count))
                return ClonedVoices.resolveVoice(rawID, bookID: nil)
            }
            if id == "self-clone" {
                if let first = ClonedVoices.entries().first(where: \.isPlayable) {
                    return ClonedVoices.resolveVoice(first.id, bookID: nil)
                }
                return nil
            }
            let pair = resolveStudioVoices(for: language)
            return id == "studio-su" ? (pair.secondary ?? pair.primary) : pair.primary
        }()

        if let targetVoice,
           let speech = try? await targetVoice.render(text, language: language),
           !Task.isCancelled {
            await pcmPlayer.play(speech, rate: 1.0, volume: BookPlaybackGain(linearVolume: 1, boostGain: 1))
            return
        }

        guard !Task.isCancelled else { return }
        let sysVoices = Self.distinctSystemVoices(for: language)
        let delegate = StudioSpeechDelegate()
        studioDelegate = delegate
        let synth = replySynth ?? AVSpeechSynthesizer()
        replySynth = synth
        synth.delegate = delegate
        let picked = id == "studio-su" ? sysVoices.secondary : sysVoices.primary
        await delegate.speak(synthesizer: synth, text: text, voice: picked, rate: 1.0, pitch: id == "studio-su" ? 1.05 : 0.98)
    }

    func stopAudition() {
        _pcmPlayer?.stop()
        studioDelegate?.cancelActive()
        replySynth?.stopSpeaking(at: .immediate)
    }

    // MARK: Blind Clip-Marking ("记这句 H") & Audio Micro-Clip Replay

    @discardableResult
    func markCurrentMoment(thought: String? = nil) async -> PodcastClip? {
        guard let issue = activeIssue else { return nil }
        let sents = sentences(for: issue.id)
        let win = resolveClipWindow(sentences: sents, tPress: currentTime, durationSec: duration)
        let quote = win.quoteText.isEmpty
            ? String(localized: "原声片段 \(PodcastFormat.clock(win.t0)) – \(PodcastFormat.clock(win.t1))")
            : win.quoteText

        // Deduplicate: pressing clip repeatedly at the same moment/sentence returns the existing clip
        // instead of creating identical duplicate entries.
        if let existing = clips(for: issue.id).first(where: {
            abs($0.t0 - win.t0) < 1.5 && $0.quoteText == quote
        }) {
            lastNotice = String(localized: "这段原声已在书摘中")
            return existing
        }

        var relPath: String?
        if let url = resolvedAudioURL(for: issue), url.isFileURL {
            relPath = await sliceLocalClip(from: url, t0: win.t0, t1: win.t1)
        }

        guard let saved = try? core.podcastAddClip(
            issueId: issue.id,
            t0: win.t0,
            t1: win.t1,
            speaker: win.speaker,
            quoteText: quote,
            thought: thought,
            audioRelPath: relPath
        ) else { return nil }
        reload()
        lastNotice = String(localized: "已记下这句原声")
        return saved
    }

    func deleteClip(_ clip: PodcastClip) {
        try? core.podcastDeleteClip(clipId: clip.id)
        reload()
    }

    /// Replays a saved audio micro-clip (from `Today's Review` or sidebar `原声摘`).
    func replayClip(_ clip: PodcastClip) {
        if playingClipID == clip.id {
            clipPlayer?.stop()
            playingClipID = nil
            return
        }
        clipPlayer?.stop()
        if let rel = clip.audioRelPath {
            let full = URL(filePath: core.podcastClipsDir()).appending(path: rel)
            if FileManager.default.fileExists(atPath: full.path()),
               let p = try? AVAudioPlayer(contentsOf: full) {
                clipPlayer = p
                playingClipID = clip.id
                p.play()
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(max(1.0, clip.t1 - clip.t0 + 0.3)))
                    if self?.playingClipID == clip.id { self?.playingClipID = nil }
                }
                return
            }
        }
        // Fallback: jump the source issue to clip.t0 and play.
        if let iss = issue(clip.issueId) {
            start(iss, from: clip.t0)
        }
    }

    // MARK: Cut-in Q&A ("插话")

    @discardableResult
    func submitInterrupt(issueID: String, question: String) async -> PodcastInterrupt? {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let iss = issue(issueID) else { return nil }
        let atSec = currentTime
        let sents = sentences(for: issueID)
        let contextLines = sents
            .filter { $0.t0 <= atSec + 2 && $0.t1 >= max(0, atSec - 180) }
            .suffix(10)
            .map { ($0.speaker.map { "\($0): " } ?? "") + $0.textOrig }
            .joined(separator: "\n")

        let answer: String
        let cfg = CompanionConfig.current
        if cfg.isReady {
            let sys = "你是正在陪用户听播客的书伴。回答简短克制（2–4 句话），严格基于已听到的片段内容，不要剧透后面未听到的部分。"
            let usr = "节目：《\(iss.title)》（\(iss.showTitle)）\n当前位置：\(PodcastFormat.clock(atSec))\n刚才听到的内容：\n\(contextLines)\n\n用户插话提问：\(q)"
            if let reply = try? await Companion.answer(cfg, system: sys, prompt: usr, maxTokens: 512, fast: true, source: .podcast), !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                answer = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                answer = offlineInterruptReply(question: q, context: contextLines, issue: iss)
            }
        } else {
            answer = offlineInterruptReply(question: q, context: contextLines, issue: iss)
        }

        guard let saved = try? core.podcastAddInterrupt(issueId: issueID, atSec: atSec, question: q, answer: answer) else {
            return nil
        }
        interrupts[issueID] = (try? core.podcastInterrupts(issueId: issueID)) ?? []
        return saved
    }

    private func offlineInterruptReply(question: String, context: String, issue: PodcastIssue) -> String {
        if context.isEmpty {
            return String(localized: "已记下你在《\(issue.title)》此处的问题「\(question)」。在设置里连上书伴模型后，插话可以结合上下文与书架笔记实时作答。")
        }
        return String(localized: "已锚定到刚才听到的片段并存入边注。配置书伴模型后，这里会直接结合你的在读书籍与上下文回答「\(question)」。")
    }

    // MARK: Private Helpers

    private func setupAudioObservers() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .yyAudioClaimed, object: nil, queue: .main) { [weak self] note in
            let isOther = (note.object as AnyObject?) !== self
            MainActor.assumeIsolated {
                guard let self, isOther else { return }
                if self.isPlaying { self.pause() }
                self.releaseRemote()
            }
        })
        #if os(iOS)
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let began = type == AVAudioSession.InterruptionType.began.rawValue
            let resume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
            MainActor.assumeIsolated {
                guard let self, self.ownsRemote else { return }
                if began, self.isPlaying {
                    self.pause()
                } else if resume, !self.isPlaying, self.activeIssue != nil {
                    self.togglePlay()
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                self.pause()
            }
        })
        #endif
    }

    private func claimRemote() {
        NotificationCenter.default.post(name: .yyAudioClaimed, object: self)
        guard !ownsRemote else { return }
        ownsRemote = true
        let center = MPRemoteCommandCenter.shared()
        let handlers: [(MPRemoteCommand, @MainActor @Sendable (PodcastHub) -> Void)] = [
            (center.playCommand, { if !$0.isPlaying { $0.togglePlay() } }),
            (center.pauseCommand, { if $0.isPlaying { $0.pause() } }),
            (center.togglePlayPauseCommand, { $0.togglePlay() }),
            (center.skipBackwardCommand, { $0.skip(by: -15) }),
            (center.skipForwardCommand, { $0.skip(by: 30) }),
            (center.previousTrackCommand, { $0.skip(by: -15) }),
            (center.nextTrackCommand, { $0.skip(by: 30) }),
            (center.bookmarkCommand, { hub in Task { _ = await hub.markCurrentMoment() } }),
        ]
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipForwardCommand.preferredIntervals = [30]
        for (command, action) in handlers {
            command.isEnabled = true
            let target = command.addTarget(handler: Self.remoteCommand { [weak self] in
                guard let self else { return }
                action(self)
            })
            remoteTargets.append((command, target))
        }
        let pos = center.changePlaybackPositionCommand
        pos.isEnabled = true
        remoteTargets.append((pos, pos.addTarget(handler: Self.remotePositionCommand { [weak self] sec in
            self?.seek(to: sec)
        })))
        let speeds = center.changePlaybackRateCommand
        speeds.isEnabled = true
        speeds.supportedPlaybackRates = Self.supportedRates.map { NSNumber(value: $0) }
        remoteTargets.append((speeds, speeds.addTarget(handler: Self.remoteRateCommand { [weak self] r in
            self?.rate = r
        })))
    }

    private func releaseRemote() {
        for (command, target) in remoteTargets {
            command.removeTarget(target)
        }
        remoteTargets = []
        ownsRemote = false
    }

    nonisolated private static func remoteCommand(_ work: @escaping @MainActor @Sendable () -> Void) -> @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { _ in
            Task { @MainActor in work() }
            return .success
        }
    }

    nonisolated private static func remotePositionCommand(_ work: @escaping @MainActor @Sendable (Double) -> Void) -> @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { event in
            guard let sec = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in work(sec) }
            return .success
        }
    }

    nonisolated private static func remoteRateCommand(_ work: @escaping @MainActor @Sendable (Float) -> Void) -> @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { event in
            guard let rate = (event as? MPChangePlaybackRateCommandEvent)?.playbackRate else { return .commandFailed }
            Task { @MainActor in work(rate) }
            return .success
        }
    }

    private func resolveStudioVoices(for language: String) -> (primary: (any Voice)?, secondary: (any Voice)?) {
        let kokoroVoices = KokoroModel.isInstalled ? KokoroModel.builtinVoices(for: language) : []
        if studioVoiceStyle.hasPrefix("cloned:") {
            let rawID = String(studioVoiceStyle.dropFirst("cloned:".count))
            if isVoiceRemembered("clone-\(rawID)"),
               let cloned = ClonedVoices.resolveVoice(rawID, bookID: nil) {
                let partner = kokoroVoices.first { $0.speaker.gender == .f } ?? kokoroVoices.first
                return (cloned, partner ?? cloned)
            }
        }
        guard !kokoroVoices.isEmpty else { return (nil, nil) }
        let male = kokoroVoices.first { $0.speaker.narrator && $0.speaker.gender == .m }
            ?? kokoroVoices.first { $0.speaker.gender == .m }
            ?? kokoroVoices.first
        let female = kokoroVoices.first { $0.speaker.narrator && $0.speaker.gender == .f && $0.id != male?.id }
            ?? kokoroVoices.first { $0.speaker.gender == .f && $0.id != male?.id }
            ?? kokoroVoices.first { $0.id != male?.id }
            ?? male
        let primary = isVoiceRemembered("studio-lin") ? male : female
        if studioVoiceStyle == "studio-solo-zh" {
            return (primary, primary)
        }
        let secondary = isVoiceRemembered("studio-su") ? female : male
        return (primary, secondary)
    }

    nonisolated fileprivate static func distinctSystemVoices(for language: String) -> (primary: AVSpeechSynthesisVoice?, secondary: AVSpeechSynthesisVoice?) {
        let prefix = language.lowercased().hasPrefix("en") ? "en" : "zh"
        let matching = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix(prefix) }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
        let first = matching.first ?? AVSpeechSynthesisVoice(language: prefix == "en" ? "en-US" : "zh-CN")
        let second = matching.first { $0.identifier != first?.identifier } ?? first
        return (first, second)
    }

    nonisolated private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        guard current == .notDetermined else { return current }
        return await withCheckedContinuation { cont in
            let resumed = Mutex(false)
            SFSpeechRecognizer.requestAuthorization { status in
                let shouldResume = resumed.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                if shouldResume {
                    cont.resume(returning: status)
                }
            }
        }
    }

    func resolvedAudioURL(for issue: PodcastIssue) -> URL? {
        if let local = issue.localAudioPath, !local.isEmpty, FileManager.default.fileExists(atPath: local) {
            return URL(filePath: local)
        }
        if let cached = downloadedAudioURL(for: issue.id) {
            return cached
        }
        if let remote = issue.audioUrl, !remote.isEmpty, let url = URL(string: remote) {
            return url
        }
        return nil
    }

    private func playAVPlayer(url: URL, from startAt: Double, issue: PodcastIssue) {
        #if os(iOS)
        AudioMixPrefs.activatePodcastSession()
        #endif
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain
        let tap = audioTap
        Task { @MainActor in
            if let track = try? await item.asset.loadTracks(withMediaType: .audio).first {
                item.audioMix = VoiceTap.mix(track, tap)
            }
        }
        let player = AVPlayer(playerItem: item)
        let resolved = resolvedPlaybackGain(for: issue.id)
        player.volume = resolved.linearVolume
        audioTap.gain = resolved.boostGain
        avPlayer = player

        if startAt > 0.5 {
            player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600))
        }

        let interval = CMTime(seconds: 0.06, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                let sec = time.seconds
                if sec.isFinite && sec >= 0 {
                    if let d = self.avPlayer?.currentItem?.duration.seconds, d.isFinite && d > 0, abs(self.duration - d) > 0.05 {
                        self.duration = d
                    }
                    if self.isPlaying, self.stepMode, let id = self.activeIssueID {
                        let spoken = self.sentences(for: id).filter { $0.skipReason == nil }
                        let target = (self.followSentenceID.flatMap { fid in spoken.first(where: { $0.id == fid }) })
                            ?? spoken.first(where: { self.currentTime >= $0.t0 && self.currentTime <= $0.t1 })
                            ?? spoken.first(where: { sec >= $0.t0 && sec <= $0.t1 })
                        if let target, target.t1 > target.t0 + 0.15 {
                            if self.followSentenceID == nil {
                                self.followSentenceID = target.id
                            }
                            if sec >= target.t1 - 0.05 {
                                let outcome = playbackAfterSentenceEnd(
                                    stepMode: self.stepMode,
                                    sleepTriggered: false,
                                    loopEnabled: false,
                                    loopWraps: false
                                )
                                switch outcome {
                                case .pauseAtDone, .sleepAtDone, .sleepAtLoop, .sleepAtNext:
                                    self.currentTime = target.t1
                                    self.activeSentenceID = target.id
                                    self.pause(asEndOfSentence: true)
                                    return
                                case .loopBack, .advance:
                                    break
                                }
                            }
                        }
                    }
                    self.currentTime = sec
                    self.updateActiveSentence()
                    self.savePlaybackProgress(force: false)
                }
            }
        }
        itemEndObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleIssueFinished()
            }
        }
        player.playImmediately(atRate: rate)
        isPlaying = true
        updateNowPlaying(issue)
    }

    private func playStudioScript(issueID: String, from startAt: Double) {
        studioSpeechTask?.cancel()
        _pcmPlayer?.stop()
        studioDelegate?.cancelActive()
        studioSynth?.stopSpeaking(at: .immediate)
        let sents = sentences(for: issueID)
        guard !sents.isEmpty else {
            isPlaying = false
            return
        }
        #if os(iOS)
        AudioMixPrefs.activatePodcastSession()
        #endif
        let synth = studioSynth ?? AVSpeechSynthesizer()
        studioSynth = synth
        let delegate = StudioSpeechDelegate()
        studioDelegate = delegate
        synth.delegate = delegate
        isPlaying = true
        if let last = sents.last { duration = max(duration, last.t1) }

        let startIndex = sents.firstIndex(where: { $0.t1 > startAt }) ?? 0
        let iss = issue(issueID)
        let track = iss?.track ?? .original
        let lang = iss?.language ?? "zh-Hans"
        let baseSpokenLang = track == .dub ? "zh-CN" : (lang.hasPrefix("en") ? "en-US" : "zh-CN")
        KokoroDownload.shared.startIfWifi(for: baseSpokenLang)
        if let iss { updateNowPlaying(iss) }

        var speakerSlots: [String: Int] = [:]
        for sent in sents {
            let name = (sent.speaker ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !name.isEmpty, speakerSlots[name] == nil {
                speakerSlots[name] = speakerSlots.count
            }
        }

        func sentenceSpeechInput(_ s: MagazineSentence, index: Int) -> (text: String, lang: String, secondSpeaker: Bool) {
            let spokenText: String
            let spokenLang: String
            switch track {
            case .dub:
                spokenText = s.textTrans ?? s.textOrig
                spokenLang = "zh-CN"
            case .coach:
                spokenText = s.coachNote.map { "\(s.textOrig) \($0)" } ?? s.textOrig
                spokenLang = lang.hasPrefix("en") ? "en-US" : "zh-CN"
            case .original:
                spokenText = s.textOrig
                spokenLang = lang.hasPrefix("en") ? "en-US" : "zh-CN"
            }
            let spk = (s.speaker ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isSecond = if let slot = speakerSlots[spk] {
                slot % 2 == 1
            } else {
                index % 2 == 1
            }
            return (spokenText, spokenLang, isSecond)
        }

        studioSpeechTask = Task { [weak self] in
            guard let self else { return }
            let sysVoices = Self.distinctSystemVoices(for: baseSpokenLang)
            var prefetched: (index: Int, engine: String, task: Task<Speech?, Never>)?
            var trackedTts = false

            @MainActor func startRender(at i: Int) -> (engine: String, task: Task<Speech?, Never>)? {
                guard i < sents.count, sents[i].skipReason == nil else { return nil }
                let info = sentenceSpeechInput(sents[i], index: i)
                let pair = self.resolveStudioVoices(for: info.lang)
                guard let voice = info.secondSpeaker ? (pair.secondary ?? pair.primary) : pair.primary else {
                    return nil
                }
                let engine = AirTraffic.ttsEngine(for: voice)
                return (engine, Task { try? await voice.render(info.text, language: info.lang) })
            }

            var idx = startIndex
            while idx < sents.count {
                if Task.isCancelled { break }
                let s = sents[idx]
                if s.skipReason != nil {
                    idx += 1
                    continue
                }
                self.currentTime = s.t0
                self.activeSentenceID = s.id
                if self.stepMode {
                    self.followSentenceID = s.id
                }
                if let iss = self.issue(issueID) { self.updateNowPlaying(iss) }

                let info = sentenceSpeechInput(s, index: idx)
                let currentRender: (engine: String, task: Task<Speech?, Never>)? = if let pre = prefetched, pre.index == idx {
                    (pre.engine, pre.task)
                } else {
                    startRender(at: idx)
                }
                if let nextIdx = ((idx + 1) ..< sents.count).first(where: { sents[$0].skipReason == nil }),
                   let nextRender = startRender(at: nextIdx) {
                    prefetched = (nextIdx, nextRender.engine, nextRender.task)
                } else {
                    prefetched = nil
                }

                // Smoothly advance `currentTime` across [s.t0, s.t1] during spoken synthesis so
                // Studio & Dub tracks also highlight word-by-word in lockstep.
                let spanStart = s.t0
                let spanDur = max(0.3, s.t1 - s.t0)
                let startedAt = Date()
                let wordTicker = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(60))
                        guard let self, !Task.isCancelled, self.isPlaying, self.activeSentenceID == s.id else { break }
                        let elapsed = Date().timeIntervalSince(startedAt) * Double(max(0.4, self.rate))
                        self.currentTime = min(s.t1, spanStart + min(spanDur, elapsed))
                    }
                }

                if let currentRender, let rendered = await currentRender.task.value, !Task.isCancelled {
                    if !trackedTts {
                        trackedTts = true
                        AirTraffic.trackTtsStarted(engine: currentRender.engine, surface: "podcast")
                    }
                    await self.pcmPlayer.play(rendered, rate: self.rate, volume: self.resolvedPlaybackGain(for: issueID))
                } else if !Task.isCancelled {
                    if !trackedTts {
                        trackedTts = true
                        AirTraffic.trackTtsStarted(engine: "system", surface: "podcast")
                    }
                    let chosenSys = (info.secondSpeaker && self.studioVoiceStyle != "studio-solo-zh") ? sysVoices.secondary : sysVoices.primary
                    let fallbackPitch: Float = (info.secondSpeaker && chosenSys?.identifier == sysVoices.primary?.identifier && self.studioVoiceStyle != "studio-solo-zh") ? 1.06 : 1.0
                    await delegate.speak(
                        synthesizer: synth,
                        text: info.text,
                        voice: chosenSys,
                        rate: self.rate,
                        pitch: fallbackPitch,
                        volume: self.resolvedPlaybackGain(for: issueID).linearVolume
                    )
                }
                wordTicker.cancel()
                if Task.isCancelled { break }
                self.currentTime = s.t1
                self.savePlaybackProgress(force: false)

                let outcome = playbackAfterSentenceEnd(
                    stepMode: self.stepMode,
                    sleepTriggered: false,
                    loopEnabled: false,
                    loopWraps: false
                )
                switch outcome {
                case .pauseAtDone, .sleepAtDone, .sleepAtLoop, .sleepAtNext:
                    prefetched?.task.cancel()
                    self.isPlaying = false
                    self.sentencePlayState = .pausedAtEnd
                    if let iss = self.issue(issueID) { self.updateNowPlaying(iss) }
                    return
                case .loopBack, .advance:
                    idx += 1
                }
            }
            prefetched?.task.cancel()
            if !Task.isCancelled {
                self.handleIssueFinished()
            }
        }
    }

    private func stopAudioOnly() {
        if let obs = timeObserver {
            avPlayer?.removeTimeObserver(obs)
            timeObserver = nil
        }
        if let end = itemEndObserver {
            NotificationCenter.default.removeObserver(end)
            itemEndObserver = nil
        }
        avPlayer?.pause()
        avPlayer = nil
        studioSpeechTask?.cancel()
        studioSpeechTask = nil
        _pcmPlayer?.stop()
        studioDelegate?.cancelActive()
        studioSynth?.stopSpeaking(at: .immediate)
        isPlaying = false
        isDucked = false
        audioTap.gain = 1
    }

    private func applyRate() {
        _pcmPlayer?.setRate(rate)
        if isPlaying, let avPlayer {
            avPlayer.rate = rate
        }
        if let issue = activeIssue { updateNowPlaying(issue) }
    }

    private func updateActiveSentence() {
        guard let id = activeIssueID else { return }
        let sents = sentences(for: id)
        guard !sents.isEmpty else { return }
        let t = currentTime
        // O(1) fast path: most 60ms ticks stay inside the already-active sentence.
        if let curID = activeSentenceID,
           let curIdx = sents.firstIndex(where: { $0.id == curID }) {
            let cur = sents[curIdx]
            if cur.skipReason == nil && t >= cur.t0 && t <= cur.t1 {
                return
            }
            if curIdx + 1 < sents.count {
                let next = sents[curIdx + 1]
                if next.skipReason == nil && t >= next.t0 && t <= next.t1 {
                    activeSentenceID = next.id
                    if let issue = activeIssue { publishCaption(issue) }
                    return
                }
            }
        }
        // Binary search by t0 (sentences are ordered chronologically), scanning nearby for skipReason == nil.
        var lo = 0
        var hi = sents.count - 1
        var best = -1
        while lo <= hi {
            let mid = lo + ((hi - lo) >> 1)
            if sents[mid].t0 <= t {
                best = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        var chosen: MagazineSentence?
        if best >= 0 {
            for idx in stride(from: best, through: 0, by: -1) {
                let s = sents[idx]
                if s.skipReason == nil {
                    chosen = s
                    break
                }
            }
        }
        if chosen == nil {
            chosen = sents.first(where: { $0.skipReason == nil })
        }
        if let chosen, activeSentenceID != chosen.id {
            activeSentenceID = chosen.id
            if let issue = activeIssue { publishCaption(issue) }
        }
    }

    @concurrent nonisolated private static func persistPodcastPlayback(
        core: YuyueCore,
        issueID: String,
        positionSec: Double,
        durationSec: UInt32?
    ) async {
        try? core.podcastSavePlayback(issueId: issueID, positionSec: positionSec, durationSec: durationSec)
    }

    private func savePlaybackProgress(force: Bool) {
        guard let id = activeIssueID else { return }
        if !force && Date().timeIntervalSince(lastSavedPositionAt) < 4 { return }
        lastSavedPositionAt = .now
        let dur = duration > 0 ? UInt32(duration.rounded()) : nil
        let pos = currentTime
        if force {
            try? core.podcastSavePlayback(issueId: id, positionSec: pos, durationSec: dur)
        } else {
            let core = self.core
            Task {
                await Self.persistPodcastPlayback(core: core, issueID: id, positionSec: pos, durationSec: dur)
            }
        }
    }

    private func handleIssueFinished() {
        isPlaying = false
        savePlaybackProgress(force: true)
        if let issue = activeIssue { updateNowPlaying(issue) }
        CaptionEngine.shared.endPlayback(source: .podcast)
        reload()
    }

    private func updateNowPlaying(_ issue: PodcastIssue) {
        guard ownsRemote else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: issue.title,
            MPMediaItemPropertyArtist: issue.showTitle,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
        ]
        publishCaption(issue)
    }

    private func publishCaption(_ issue: PodcastIssue) {
        let caption = CaptionEngine.shared
        caption.onTogglePlay = { [weak self] in self?.togglePlay() }
        caption.onPrevious = { [weak self] in self?.stepSentence(by: -1, for: issue, play: true) }
        caption.onNext = { [weak self] in self?.stepSentence(by: 1, for: issue, play: true) }
        caption.onMarkHeard = nil
        caption.onJumpToSource = {
            #if os(macOS)
            NSApp.activate(ignoringOtherApps: true)
            #endif
        }
        caption.onChangeRate = { [weak self] r in self?.rate = Float(r) }

        let all = sentences(for: issue.id)
        if let cur = activeSentence(for: issue.id),
           let idx = all.firstIndex(where: { $0.id == cur.id })
        {
            let dur = max(0.5, cur.t1 - cur.t0)
            let elapsed = max(0, min(dur, currentTime - cur.t0))
            let mm = Int(currentTime) / 60
            let ss = Int(currentTime) % 60
            let effRate = max(0.5, Double(rate))
            let remSec = max(0, Int(((max(0, duration - currentTime)) / effRate).rounded()))
            caption.onSeekLine = { [weak self] targetIdx in
                guard let self, all.indices.contains(targetIdx) else { return }
                self.seek(to: all[targetIdx].t0)
            }
            caption.updatePlayback(
                line: CaptionLiveLine(
                    source: .podcast,
                    bookID: issue.id,
                    bookTitle: issue.showTitle,
                    chapterTitle: issue.title,
                    text: cur.textOrig,
                    prevText: idx > 0 ? all[idx - 1].textOrig : "",
                    nextText: idx + 1 < all.count ? all[idx + 1].textOrig : "",
                    translation: cur.textTrans ?? "",
                    speaker: cur.speaker ?? "",
                    timeLabel: String(format: "%02d:%02d", mm, ss),
                    seqLabel: String(format: "%02d / %02d", idx + 1, max(1, all.count)),
                    lineIndex: idx,
                    totalLines: all.count,
                    remainingSeconds: remSec > 0 ? remSec : nil
                ),
                durationMs: dur * 1000.0,
                elapsedMs: elapsed * 1000.0,
                playing: isPlaying,
                rate: effRate
            )
        } else {
            caption.updatePlayback(
                line: CaptionLiveLine(
                    source: .podcast,
                    bookID: issue.id,
                    bookTitle: issue.showTitle,
                    chapterTitle: issue.title,
                    text: issue.title,
                    lineIndex: 0
                ),
                durationMs: max(1000, duration * 1000.0),
                elapsedMs: currentTime * 1000.0,
                playing: isPlaying,
                rate: Double(rate)
            )
        }
    }

    private func sliceLocalClip(from sourceURL: URL, t0: Double, t1: Double) async -> String? {
        let asset = AVURLAsset(url: sourceURL)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { return nil }
        let fileName = "clip-\(UUID().uuidString.prefix(10)).m4a"
        let outURL = URL(filePath: core.podcastClipsDir()).appending(path: fileName)
        session.timeRange = CMTimeRange(
            start: CMTime(seconds: max(0, t0), preferredTimescale: 600),
            duration: CMTime(seconds: max(1.0, t1 - t0), preferredTimescale: 600)
        )
        do {
            try await session.export(to: outURL, as: .m4a)
            return fileName
        } catch {
            return nil
        }
    }
}

/// Plays rendered `Speech` (`AVAudioPCMBuffer` in `Speech.format`) with live rate, independent volume boost, and ducking control.
private final class PodcastPCMPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let speed = AVAudioUnitTimePitch()
    private let boostEQ = AVAudioUnitEQ(numberOfBands: 0)
    private var continuation: CheckedContinuation<Void, Never>?
    private var generation = 0

    init() {
        boostEQ.bypass = true
        engine.attach(node)
        engine.attach(speed)
        engine.attach(boostEQ)
        engine.connect(node, to: speed, format: Speech.format)
        engine.connect(speed, to: boostEQ, format: Speech.format)
        engine.connect(boostEQ, to: engine.mainMixerNode, format: Speech.format)
    }

    func setRate(_ rate: Float) {
        speed.rate = max(0.5, min(3.0, rate))
    }

    func setVolume(_ gain: BookPlaybackGain) {
        node.volume = gain.linearVolume
        let db = gain.boostDb
        boostEQ.globalGain = db
        boostEQ.bypass = db <= 0.01
    }

    func play(_ speech: Speech, rate: Float, volume: BookPlaybackGain) async {
        stop()
        speed.rate = max(0.5, min(3.0, rate))
        setVolume(volume)
        if !engine.isRunning {
            engine.prepare()
            do {
                try engine.start()
            } catch {
                engine.stop()
                engine.reset()
                engine.connect(node, to: speed, format: Speech.format)
                engine.connect(speed, to: boostEQ, format: Speech.format)
                engine.connect(boostEQ, to: engine.mainMixerNode, format: Speech.format)
                engine.prepare()
                do {
                    try engine.start()
                } catch {
                    return
                }
            }
        }
        generation &+= 1
        let mine = generation
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                if Task.isCancelled {
                    cont.resume()
                    return
                }
                self.continuation = cont
                self.node.scheduleBuffer(speech.buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack, completionHandler: Self.onMain { [weak self] in
                    guard let self, self.generation == mine else { return }
                    self.finishContinuation()
                })
                self.node.play()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.stop()
            }
        }
    }

    func stop() {
        generation &+= 1
        if engine.isRunning {
            node.stop()
        }
        finishContinuation()
    }

    private func finishContinuation() {
        let cont = continuation
        continuation = nil
        cont?.resume()
    }

    nonisolated private static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) -> @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void {
        { _ in Task { @MainActor in work() } }
    }
}

/// Bridges `AVSpeechSynthesizerDelegate` to `async/await` for fallback Studio script playback.
private final class StudioSpeechDelegate: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<Void, Never>?
    private weak var activeSynthesizer: AVSpeechSynthesizer?

    deinit {
        continuation?.resume()
    }

    func speak(synthesizer: AVSpeechSynthesizer, text: String, voice: AVSpeechSynthesisVoice?, rate: Float, pitch: Float, volume: Float = 1.0) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        resumeIfNeeded()
        activeSynthesizer = synthesizer
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = voice
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * rate))
        utterance.pitchMultiplier = pitch
        utterance.volume = min(1, max(0, volume))
        await withTaskCancellationHandler {
            await self.awaitUtterance(utterance)
        } onCancel: {
            Task { @MainActor in
                self.cancelActive()
            }
        }
    }

    private func awaitUtterance(_ utterance: AVSpeechUtterance) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if Task.isCancelled {
                cont.resume()
                return
            }
            self.continuation = cont
            self.activeSynthesizer?.speak(utterance)
        }
    }

    func cancelActive() {
        activeSynthesizer?.stopSpeaking(at: .immediate)
        resumeIfNeeded()
    }

    private func resumeIfNeeded() {
        let cont = continuation
        continuation = nil
        cont?.resume()
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.resumeIfNeeded() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.resumeIfNeeded() }
    }
}

/// Nonisolated live microphone + `SFSpeechRecognizer` bridge for hands-free cut-in Q&A ("语音插话").
///
/// Explicitly `nonisolated` so `AVAudioEngine.inputNode.installTap` and `SFSpeechRecognizer`
/// Objective-C blocks never inherit `@MainActor` executor assertions on CoreAudio's realtime IO thread.
nonisolated private final class PodcastVoiceCapture: @unchecked Sendable {
    private struct State: @unchecked Sendable {
        var engine: AVAudioEngine?
        var request: SFSpeechAudioBufferRecognitionRequest?
        var task: SFSpeechRecognitionTask?
        var running = false
        var sampleTick: UInt32 = 0
    }

    private let state = Mutex(State())
    private static let ioQueue = DispatchQueue(label: "app.yuyue.podcast-voice-capture", qos: .userInitiated)

    func startAsync(
        localeID: String,
        onPartial: @escaping @Sendable (String) -> Void,
        onLevel: @escaping @Sendable (CGFloat) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) async -> Bool {
        await withCheckedContinuation { cont in
            Self.ioQueue.async { [self] in
                let ok = self.start(
                    localeID: localeID,
                    onPartial: onPartial,
                    onLevel: onLevel,
                    onError: onError
                )
                cont.resume(returning: ok)
            }
        }
    }

    func stopAsync() {
        Self.ioQueue.async { [self] in
            self.stop()
        }
    }

    func start(
        localeID: String,
        onPartial: @escaping @Sendable (String) -> Void,
        onLevel: @escaping @Sendable (CGFloat) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) -> Bool {
        stop()

        let candidates = Transcriber.candidateLocaleIdentifiers(for: localeID)
        guard let recognizer = candidates.lazy
            .compactMap({ SFSpeechRecognizer(locale: Locale(identifier: $0)) })
            .first(where: { $0.isAvailable }) else {
            return false
        }

        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            return false
        }
        #endif

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let hwFormat = input.inputFormat(forBus: 0)
        let outFormat = input.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0,
              outFormat.sampleRate > 0, outFormat.channelCount > 0 else {
            restorePlaybackSessionIfNeeded()
            return false
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }

        // Pass `format: nil` so AVAudioEngine uses the input node's native bus format without
        // throwing Objective-C format-mismatch NSExceptions across Bluetooth/USB route changes.
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self, weak req] buffer, _ in
            req?.append(buffer)
            guard let self else { return }
            let shouldEmit = self.state.withLock { s -> Bool in
                guard s.running else { return false }
                s.sampleTick &+= 1
                return s.sampleTick % 3 == 0
            }
            guard shouldEmit, let rms = Self.rmsLevel(of: buffer) else { return }
            let db = 20 * log10(max(rms, 1e-5))
            let normalized = CGFloat(max(0.08, min(1.0, (db + 52) / 44)))
            onLevel(normalized)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            restorePlaybackSessionIfNeeded()
            return false
        }

        state.withLock { s in
            s.engine = engine
            s.request = req
            s.running = true
            s.sampleTick = 0
        }

        let recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            let isRunning = self.state.withLock { $0.running }
            guard isRunning else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                if !text.isEmpty {
                    onPartial(text)
                }
            }
            if let error, result?.isFinal != true {
                let nsErr = error as NSError
                // Ignore benign cancellation / silence codes when the user stops dictation.
                if nsErr.code != 216 && nsErr.code != 1110 && nsErr.code != 301 {
                    onError("")
                }
            }
        }

        state.withLock { s in
            if s.running {
                s.task = recognitionTask
            } else {
                recognitionTask.cancel()
            }
        }
        return true
    }

    func stop() {
        let old = state.withLock { s -> State in
            var copy = s
            s = State()
            copy.running = false
            return copy
        }
        old.task?.cancel()
        old.request?.endAudio()
        if let engine = old.engine {
            if engine.isRunning {
                engine.stop()
            }
            engine.inputNode.removeTap(onBus: 0)
        }
        if old.engine != nil {
            restorePlaybackSessionIfNeeded()
        }
    }

    private func restorePlaybackSessionIfNeeded() {
        #if os(iOS)
        AudioMixPrefs.activatePodcastSession()
        #endif
    }

    private static func rmsLevel(of buffer: AVAudioPCMBuffer) -> Float? {
        let count = Int(buffer.frameLength)
        guard count > 0 else { return nil }
        if let floatData = buffer.floatChannelData?[0] {
            var sum: Float = 0
            for i in 0..<count {
                let s = floatData[i]
                sum += s * s
            }
            return sqrt(sum / Float(count))
        }
        if let int16Data = buffer.int16ChannelData?[0] {
            var sum: Float = 0
            let scale: Float = 1.0 / 32768.0
            for i in 0..<count {
                let s = Float(int16Data[i]) * scale
                sum += s * s
            }
            return sqrt(sum / Float(count))
        }
        return nil
    }
}

// MARK: Display helpers & StudioKind UI metadata

extension StudioKind {
    var title: String {
        switch self {
        case .weeklyDigest: String(localized: "书房周刊")
        case .bookGuide: String(localized: "难书导读")
        case .roundtable: String(localized: "跨书圆桌")
        case .vocabRadio: String(localized: "生词外语")
        }
    }

    var subtitle: String {
        switch self {
        case .weeklyDigest: String(localized: "串联本周划线、想法与听过的播客线索")
        case .bookGuide: String(localized: "读前 8 分钟热身 · 不剧透")
        case .roundtable: String(localized: "挑 2–3 本在读书同桌对谈")
        case .vocabRadio: String(localized: "本周生词编进自然对谈")
        }
    }
}

enum PodcastFormat {
    static func clock(_ sec: Double) -> String {
        let s = max(0, Int(sec.rounded()))
        let h = s / 3600
        let m = (s % 3600) / 60
        let r = s % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, r) }
        return String(format: "%02d:%02d", m, r)
    }

    static func compactDuration(_ sec: UInt32) -> String {
        let s = Int(sec)
        if s <= 0 { return "—" }
        let h = s / 3600
        let m = max(1, (s % 3600) / 60)
        if h > 0 { return String(format: "%d:%02d", h, m) }
        return String(localized: "\(m) 分")
    }

    private static let monthDayFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "M月d日"
        return fmt
    }()

    static func shortDate(_ ms: Int64) -> String {
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
        let days = Calendar.current.dateComponents([.day], from: date, to: .now).day ?? 0
        if days == 0 { return String(localized: "今天") }
        if days == 1 { return String(localized: "昨天") }
        if days > 1 && days <= 6 { return String(localized: "\(days) 天前") }
        return monthDayFormatter.string(from: date)
    }

    static func remaining(position: Double, duration: Double) -> String {
        let remSec = max(0, duration - position)
        guard duration > 0 else { return "" }
        let remMin = max(1, Int((remSec / 60).rounded()))
        if remMin >= 60 {
            let h = remMin / 60
            let m = remMin % 60
            return m > 0 ? String(localized: "剩 \(h) 小时 \(m) 分") : String(localized: "剩 \(h) 小时")
        }
        return String(localized: "剩 \(remMin) 分")
    }

    static func greeting(for date: Date = .now) -> String {
        let hour = Calendar.current.component(.hour, from: date)
        return switch hour {
        case 5..<11: String(localized: "早上好")
        case 11..<13: String(localized: "中午好")
        case 13..<18: String(localized: "下午好")
        default: String(localized: "晚上好")
        }
    }

    static func editorialDate(for date: Date = .now, compact: Bool = false) -> String {
        let cal = Calendar.current
        let comps = cal.dateComponents([.month, .day, .weekday], from: date)
        let months = ["", "一月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "十一月", "十二月"]
        let weekdaysFull = ["", "星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"]
        let weekdaysShort = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        let w = comps.weekday ?? 1
        let monthStr = (1...12).contains(m) ? months[m] : "\(m)月"
        let dayStr = chineseDay(d)
        let weekStr = (1...7).contains(w) ? (compact ? weekdaysShort[w] : weekdaysFull[w]) : ""
        return weekStr.isEmpty ? "\(monthStr)\(dayStr)" : "\(monthStr)\(dayStr) · \(weekStr)"
    }

    private static func chineseDay(_ day: Int) -> String {
        let digits = ["", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        switch day {
        case 1...9: return "\(digits[day])日"
        case 10: return "十日"
        case 11...19: return "十\(digits[day - 10])日"
        case 20: return "二十日"
        case 21...29: return "廿\(digits[day - 20])日"
        case 30: return "三十日"
        case 31: return "卅一日"
        default: return "\(day)日"
        }
    }

    static func trackLabel(_ track: PodcastTrack) -> String {
        switch track {
        case .original: String(localized: "原声")
        case .dub: String(localized: "原声线中文")
        case .coach: String(localized: "双语")
        }
    }

    static func sentenceText(_ sentence: MagazineSentence, track: PodcastTrack) -> String {
        switch track {
        case .dub: sentence.textTrans ?? sentence.textOrig
        case .original, .coach: sentence.textOrig
        }
    }
}
