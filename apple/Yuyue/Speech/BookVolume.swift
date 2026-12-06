import Foundation

/// Per-book independent listening volume state and persistence (0%–150%).
///
/// - Default: `followSystem = true` (gain `1.0`, pass-through of system media volume).
/// - Independent range: `0.0...1.5` (`0%`–`150%`), where `> 1.0` engages clean loudness boost
///   (up to `+3.52 dB` at `150%`).
/// - The 16-segment bar splits into `12` base segments (`0%–100%`) + hairline detent at `100%` +
///   `4` boost segments (`101%–150%`) with magnetic snap within ±3% of `100%`.
nonisolated struct BookVolumeState: Equatable, Sendable {
    var followSystem: Bool = true
    var volume: Float = BookVolumeStore.defaultVolume

    var clampedVolume: Float { BookVolumeStore.clamp(volume) }
    var percent: Int { Int((clampedVolume * 100).rounded()) }
    var effectiveGain: Float { followSystem ? 1 : clampedVolume }
    var isBoosted: Bool { !followSystem && percent > 100 }
}

nonisolated struct BookPlaybackGain: Equatable, Sendable {
    let linearVolume: Float
    let boostGain: Float

    var boostDb: Float {
        boostGain > 1.001 ? Float(20.0 * log10(Double(boostGain))) : 0
    }
}

nonisolated enum BookVolumeStore {
    static let defaultVolume: Float = 1.0
    static let maxVolume: Float = 1.5
    static let defaultRestoreVolume: Float = 0.7
    static let minRestoreVolume: Float = 0.15
    static let baseSegments = 12
    static let boostSegments = 4
    static let totalSegments = baseSegments + boostSegments
    static let snap100Threshold: Float = 0.03
    private static let baseBarRatio: Float = Float(baseSegments) / Float(totalSegments) // 0.75

    static func followKey(_ bookID: String) -> String { "listen.vol.follow.\(bookID)" }
    static func levelKey(_ bookID: String) -> String { "listen.vol.level.\(bookID)" }

    static func clamp(_ value: Float) -> Float {
        guard !value.isNaN, !value.isInfinite else { return defaultVolume }
        return min(maxVolume, max(0, value))
    }

    /// Maps normalized horizontal drag ratio (`0...1`) across the `12 | 4` segmented bar
    /// into volume (`0.0...1.5`), snapping magnetically onto `1.0` (`100%`) within ±3%.
    static func volumeFromBarRatio(_ ratio: Float, snapTo100: Bool = true) -> Float {
        let r = (ratio.isNaN || ratio.isInfinite) ? baseBarRatio : min(1, max(0, ratio))
        let raw: Float = if r <= baseBarRatio {
            (r / baseBarRatio) * 1.0
        } else {
            1.0 + ((r - baseBarRatio) / (1.0 - baseBarRatio)) * (maxVolume - 1.0)
        }
        let snapped = (snapTo100 && abs(raw - 1.0) <= snap100Threshold) ? 1.0 : raw
        return clamp(snapped)
    }

    static func load(bookID: String, defaults: UserDefaults = .standard) -> BookVolumeState {
        guard !bookID.isEmpty else { return BookVolumeState() }
        let followKey = Self.followKey(bookID)
        let levelKey = Self.levelKey(bookID)
        let follow = defaults.object(forKey: followKey) as? Bool ?? true
        let level: Float
        if let saved = defaults.object(forKey: levelKey) as? NSNumber {
            level = clamp(saved.floatValue)
        } else {
            level = defaultVolume
        }
        return BookVolumeState(followSystem: follow, volume: level)
    }

    static func save(bookID: String, state: BookVolumeState, defaults: UserDefaults = .standard) {
        guard !bookID.isEmpty else { return }
        defaults.set(state.followSystem, forKey: followKey(bookID))
        defaults.set(state.clampedVolume, forKey: levelKey(bookID))
    }

    static func resolvePlaybackGain(
        baseGain: Float = 1,
        state: BookVolumeState,
        fadeFactor: Float = 1
    ) -> BookPlaybackGain {
        let base = (baseGain.isNaN || baseGain <= 0) ? 1 : min(4.0, max(0.01, baseGain))
        let fade = fadeFactor.isNaN ? 1 : min(1, max(0, fadeFactor))
        let combined = min(5.62, max(0, base * state.effectiveGain * fade))
        if combined <= 1 {
            return BookPlaybackGain(linearVolume: combined, boostGain: 1)
        } else {
            return BookPlaybackGain(linearVolume: 1, boostGain: combined)
        }
    }

    static func effectivePlaybackVolume(
        baseGain: Float = 1,
        state: BookVolumeState,
        fadeFactor: Float = 1
    ) -> Float {
        resolvePlaybackGain(baseGain: baseGain, state: state, fadeFactor: fadeFactor).linearVolume
    }

    /// Toggles mute from the speaker button:
    /// - If following system or audible (> 0%), mutes this book (`followSystem = false, volume = 0`).
    /// - If muted, restores `lastNonZero` (falling back to `defaultRestoreVolume`).
    static func toggleMute(
        current: BookVolumeState,
        lastNonZero: Float
    ) -> (state: BookVolumeState, remembered: Float) {
        let clampedRestore = clamp(lastNonZero)
        let safeRestore = clampedRestore >= minRestoreVolume ? clampedRestore : defaultRestoreVolume
        if current.followSystem || current.clampedVolume > 0.005 {
            let remembered = (!current.followSystem && current.clampedVolume >= minRestoreVolume)
                ? current.clampedVolume
                : safeRestore
            return (BookVolumeState(followSystem: false, volume: 0), remembered)
        } else {
            return (BookVolumeState(followSystem: false, volume: safeRestore), safeRestore)
        }
    }
}
