#if os(iOS)
import ActivityKit
import Foundation
import YuyueCore

/// Manages the iOS Dynamic Island & Lock Screen Live Activity (`ActivityKit`) for 语阅伴听.
/// Works alongside `IOSCaptionPiPController`: Live Activity provides native Dynamic Island +
/// Lock Screen sentence tracking and 1-tap playback/speed controls, while Picture-in-Picture
/// continues providing smooth token-by-token sweeping lyrics over other apps.
@Observable
final class IOSLiveActivityController {
    static let shared = IOSLiveActivityController()

    private(set) var isActive = false

    @ObservationIgnored private weak var engine: CaptionEngine?
    @ObservationIgnored private var currentActivityID: String?
    @ObservationIgnored private var lastState: YuyueCaptionActivityAttributes.ContentState?

    private init() {}

    func attach(engine: CaptionEngine) {
        self.engine = engine
        YuyueLiveActivityBridge.onTogglePlay = { [weak engine] in
            engine?.togglePreviewOrLivePlay()
        }
        YuyueLiveActivityBridge.onPrevious = { [weak engine] in
            engine?.stepPreviewOrLive(delta: -1)
        }
        YuyueLiveActivityBridge.onNext = { [weak engine] in
            engine?.stepPreviewOrLive(delta: 1)
        }
        YuyueLiveActivityBridge.onStepRate = { [weak engine] delta in
            engine?.stepRate(delta: delta)
        }
        YuyueLiveActivityBridge.onCycleRate = { [weak engine] in
            engine?.cycleRate()
        }
        syncFromEngine(engine)
    }

    func syncFromEngine(_ engine: CaptionEngine) {
        let shouldRun = engine.settings.enabled
            && engine.presentationMode == .island
            && engine.isSessionActive
            && !engine.pausedAutoFaded
            && ActivityAuthorizationInfo().areActivitiesEnabled

        guard shouldRun else {
            endAllActivities()
            return
        }

        let live = engine.displayLine
        let nextState = makeContentState(engine: engine, live: live)
        if let activeID = resolveActiveActivityID() {
            if lastState == nextState { return }
            lastState = nextState
            isActive = true
            let staleDate = Date().addingTimeInterval(1800)
            Task {
                await Self.updateActivity(id: activeID, state: nextState, staleDate: staleDate)
            }
        } else {
            let attributes = YuyueCaptionActivityAttributes(bookID: live.bookID ?? "yuyue")
            let content = ActivityContent(state: nextState, staleDate: Date().addingTimeInterval(1800))
            do {
                let activity = try Activity.request(attributes: attributes, content: content, pushType: nil)
                currentActivityID = activity.id
                lastState = nextState
                isActive = true
            } catch {
                isActive = false
            }
        }
    }

    func endAllActivities() {
        lastState = nil
        isActive = false
        let hadID = currentActivityID != nil
        currentActivityID = nil
        guard hadID || !Activity<YuyueCaptionActivityAttributes>.activities.isEmpty else { return }
        Task {
            await Self.endAllRunningActivities()
        }
    }

    private func resolveActiveActivityID() -> String? {
        let active = Activity<YuyueCaptionActivityAttributes>.activities.filter { $0.activityState == .active }
        if let id = currentActivityID, active.contains(where: { $0.id == id }) {
            return id
        }
        if let first = active.first {
            currentActivityID = first.id
            return first.id
        }
        currentActivityID = nil
        return nil
    }

    @concurrent
    private static func updateActivity(
        id: String,
        state: YuyueCaptionActivityAttributes.ContentState,
        staleDate: Date
    ) async {
        guard let act = Activity<YuyueCaptionActivityAttributes>.activities.first(where: { $0.id == id && $0.activityState == .active }) else {
            return
        }
        await act.update(ActivityContent(state: state, staleDate: staleDate))
    }

    @concurrent
    private static func endAllRunningActivities() async {
        for act in Activity<YuyueCaptionActivityAttributes>.activities {
            await act.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func makeContentState(
        engine: CaptionEngine,
        live: CaptionLiveLine
    ) -> YuyueCaptionActivityAttributes.ContentState {
        let title = live.bookTitle.isEmpty ? String(localized: "语阅") : live.bookTitle
        let subText: String = {
            guard engine.settings.rows >= 2 else { return "" }
            switch engine.settings.subMode {
            case .translation: return live.translation
            case .nextLine: return live.nextText
            case .meta: return live.chapterTitle
            case .auto: return !live.translation.isEmpty ? live.translation : live.nextText
            }
        }()
        let remMin: Int = {
            guard let sec = live.remainingSeconds, sec > 0 else { return 0 }
            return max(1, Int((Double(sec) / 60.0).rounded()))
        }()
        let cappedWeights: [Double] = {
            guard live.isUnpairedAudiobook, !live.chapterWeights.isEmpty else { return [] }
            let total = live.chapterWeights.count
            if total <= 12 { return live.chapterWeights }
            let start = max(0, min(total - 12, live.lineIndex - 6))
            return Array(live.chapterWeights[start..<min(total, start + 12)])
        }()
        return YuyueCaptionActivityAttributes.ContentState(
            bookTitle: String(title.prefix(48)),
            chapterTitle: String(live.chapterTitle.prefix(48)),
            text: String(live.text.prefix(160)),
            subText: String(subText.prefix(90)),
            lineIndex: live.lineIndex,
            totalLines: live.totalLines,
            remainingMinutes: remMin,
            timeLabel: live.timeLabel,
            isPlaying: engine.isPlaying,
            playbackRate: engine.playbackRate,
            isUnpairedAudiobook: live.isUnpairedAudiobook,
            chapterProgress: live.chapterProgress,
            chapterWeights: cappedWeights,
            coverToneIndex: Self.deterministicToneIndex(for: title),
            coverMonogram: String(title.prefix(2)),
            accentHex: engine.settings.accentHex
        )
    }

    /// Deterministic FNV-1a 64-bit tone index matching `CaptionClothTone.palette` (0..<5).
    private static func deterministicToneIndex(for key: String) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return Int(hash % 5)
    }
}
#endif
