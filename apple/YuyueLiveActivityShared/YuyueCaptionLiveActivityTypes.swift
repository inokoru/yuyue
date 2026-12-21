#if os(iOS)
import ActivityKit
import AppIntents
import Foundation

// MARK: - ActivityKit Attributes & ContentState (Shared by Yuyue App & YuyueLiveActivity Extension)

nonisolated struct YuyueCaptionActivityAttributes: ActivityAttributes {
    public nonisolated struct ContentState: Codable, Hashable, Sendable {
        var bookTitle: String
        var chapterTitle: String
        var text: String
        var subText: String
        var lineIndex: Int
        var totalLines: Int
        var remainingMinutes: Int
        var timeLabel: String
        var isPlaying: Bool
        var playbackRate: Double
        var isUnpairedAudiobook: Bool
        var chapterProgress: Double
        var chapterWeights: [Double]
        var coverToneIndex: Int
        var coverMonogram: String
        var accentHex: String

        var rateLabel: String {
            let rounded = (playbackRate * 100).rounded() / 100
            if rounded == rounded.rounded() {
                return "\(Int(rounded))×"
            }
            var str = String(format: "%.2f", rounded)
            while str.hasSuffix("0") { str.removeLast() }
            if str.hasSuffix(".") { str.removeLast() }
            return "\(str)×"
        }
    }

    var bookID: String
}

// MARK: - In-Process Dispatch Bridge for iOS 17+ LiveActivityIntents

/// Wired at app launch by `IOSLiveActivityController`; `LiveActivityIntent` executes inside the
/// host app process while audio playback is active, forwarding taps directly to `CaptionEngine`.
@MainActor
enum YuyueLiveActivityBridge {
    static var onTogglePlay: (() -> Void)?
    static var onPrevious: (() -> Void)?
    static var onNext: (() -> Void)?
    static var onStepRate: ((Int) -> Void)?
    static var onCycleRate: (() -> Void)?
}

// MARK: - Interactive Live Activity Intents (Zero App Groups Required)

struct CaptionTogglePlayIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "播放或暂停朗读"
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        YuyueLiveActivityBridge.onTogglePlay?()
        return .result()
    }
}

struct CaptionPreviousSentenceIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "上一句"
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        YuyueLiveActivityBridge.onPrevious?()
        return .result()
    }
}

struct CaptionNextSentenceIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "下一句"
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        YuyueLiveActivityBridge.onNext?()
        return .result()
    }
}

struct CaptionStepRateIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "调整朗读倍速"
    static let openAppWhenRun: Bool = false

    @Parameter(title: "步进方向")
    var delta: Int

    init() {
        self.delta = 1
    }

    init(delta: Int) {
        self.delta = delta
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        YuyueLiveActivityBridge.onStepRate?(delta)
        return .result()
    }
}

struct CaptionCycleRateIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "切换常用倍速"
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        YuyueLiveActivityBridge.onCycleRate?()
        return .result()
    }
}
#endif
