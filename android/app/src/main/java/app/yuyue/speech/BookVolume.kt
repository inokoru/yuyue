package app.yuyue.speech

import app.yuyue.design.Prefs
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.roundToInt

/**
 * Per-book independent listening volume state and persistence (0%–150%).
 *
 * - Default: `followSystem = true` (gain `1.0f`, pass-through of system media volume).
 * - Independent range: `0.0f..1.5f` (`0%`–`150%`), where `> 1.0f` engages clean loudness boost
 *   (up to `+3.52 dB` at `150%`).
 * - The 16-segment bar splits into `12` base segments (`0%–100%`) + hairline detent at `100%` +
 *   `4` boost segments (`101%–150%`) with magnetic snap within ±3% of `100%`.
 */
object BookVolumeStore {
    const val DEFAULT_VOLUME = 1.0f
    const val MAX_VOLUME = 1.5f
    const val DEFAULT_RESTORE_VOLUME = 0.7f
    const val MIN_RESTORE_VOLUME = 0.15f
    const val BASE_SEGMENTS = 12
    const val BOOST_SEGMENTS = 4
    const val TOTAL_SEGMENTS = BASE_SEGMENTS + BOOST_SEGMENTS
    const val SNAP_100_THRESHOLD = 0.03f
    private const val BASE_BAR_RATIO = BASE_SEGMENTS.toFloat() / TOTAL_SEGMENTS.toFloat() // 0.75f

    data class State(
        val followSystem: Boolean = true,
        val volume: Float = DEFAULT_VOLUME,
    ) {
        val clampedVolume: Float get() = clamp(volume)
        val percent: Int get() = (clampedVolume * 100f).roundToInt()
        val effectiveGain: Float get() = if (followSystem) 1f else clampedVolume
        val isBoosted: Boolean get() = !followSystem && percent > 100
    }

    /** Decomposed gain for engines whose native linear volume stops at `1.0f`. */
    data class PlaybackGain(
        val linearVolume: Float,
        val boostGain: Float,
    ) {
        val boostDb: Float get() = if (boostGain > 1.001f) (20.0 * log10(boostGain.toDouble())).toFloat() else 0f
        val boostMillibels: Int get() = if (boostGain > 1.001f) (2000.0 * log10(boostGain.toDouble())).roundToInt() else 0
    }

    internal fun followKey(bookID: String): String = "listen.vol.follow.$bookID"
    internal fun levelKey(bookID: String): String = "listen.vol.level.$bookID"

    fun clamp(value: Float): Float = if (value.isNaN()) DEFAULT_VOLUME else value.coerceIn(0f, MAX_VOLUME)

    /**
     * Maps normalized horizontal touch ratio (`0..1`) across the `12 | 4` segmented bar
     * into volume (`0.0f..1.5f`), with magnetic snap onto `1.0f` (`100%`) within ±3%.
     */
    fun volumeFromBarRatio(ratio: Float, snapTo100: Boolean = true): Float {
        val r = if (ratio.isNaN()) BASE_BAR_RATIO else ratio.coerceIn(0f, 1f)
        val raw = if (r <= BASE_BAR_RATIO) {
            (r / BASE_BAR_RATIO) * 1.0f
        } else {
            1.0f + ((r - BASE_BAR_RATIO) / (1f - BASE_BAR_RATIO)) * (MAX_VOLUME - 1.0f)
        }
        val snapped = if (snapTo100 && abs(raw - 1.0f) <= SNAP_100_THRESHOLD) 1.0f else raw
        return clamp(snapped)
    }

    fun load(
        bookID: String,
        readBool: (String, Boolean) -> Boolean = { k, d -> if (Prefs.isReady) Prefs.bool(k, d) else d },
        readFloat: (String, Float) -> Float = { k, d -> if (Prefs.isReady) Prefs.float(k, d) else d },
    ): State {
        if (bookID.isBlank()) return State()
        val follow = readBool(followKey(bookID), true)
        val level = clamp(readFloat(levelKey(bookID), DEFAULT_VOLUME))
        return State(followSystem = follow, volume = level)
    }

    fun save(
        bookID: String,
        state: State,
        write: (String, Any?) -> Unit = { k, v -> if (Prefs.isReady) Prefs.set(k, v) },
    ) {
        if (bookID.isBlank()) return
        write(followKey(bookID), state.followSystem)
        write(levelKey(bookID), state.clampedVolume)
    }

    /**
     * Combine base loudness normalization gain (which may itself be > 1.0 for quiet audiobooks),
     * per-book volume (`0..1.5`), and sleep fade factor (`0..1`), decomposed into a `0..1` linear
     * player volume plus a `>= 1.0` boost multiplier (capped at +15 dB / ~5.62×).
     */
    fun resolvePlaybackGain(
        baseGain: Float = 1f,
        state: State,
        fadeFactor: Float = 1f,
    ): PlaybackGain {
        val base = if (baseGain.isNaN() || baseGain <= 0f) 1f else baseGain.coerceIn(0.01f, 4.0f)
        val fade = if (fadeFactor.isNaN()) 1f else fadeFactor.coerceIn(0f, 1f)
        val combined = (base * state.effectiveGain * fade).coerceIn(0f, 5.62f)
        return if (combined <= 1f) {
            PlaybackGain(linearVolume = combined, boostGain = 1f)
        } else {
            PlaybackGain(linearVolume = 1f, boostGain = combined)
        }
    }

    /** Linear `0..1` portion of [resolvePlaybackGain]. */
    fun effectivePlaybackVolume(
        baseGain: Float = 1f,
        state: State,
        fadeFactor: Float = 1f,
    ): Float = resolvePlaybackGain(baseGain, state, fadeFactor).linearVolume

    /**
     * Toggle mute from the speaker icon.
     * - If currently following system or audible (> 0%), mute this book (`followSystem = false, volume = 0f`).
     * - If currently muted, restore [lastNonZero] (falling back to [DEFAULT_RESTORE_VOLUME]).
     */
    fun toggleMute(current: State, lastNonZero: Float): Pair<State, Float> {
        val safeRestore = clamp(lastNonZero).takeIf { it >= MIN_RESTORE_VOLUME } ?: DEFAULT_RESTORE_VOLUME
        return if (current.followSystem || current.clampedVolume > 0.005f) {
            val remembered = if (!current.followSystem && current.clampedVolume >= MIN_RESTORE_VOLUME) {
                current.clampedVolume
            } else {
                safeRestore
            }
            State(followSystem = false, volume = 0f) to remembered
        } else {
            State(followSystem = false, volume = safeRestore) to safeRestore
        }
    }
}
