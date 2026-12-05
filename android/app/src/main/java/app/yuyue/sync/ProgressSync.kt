package app.yuyue.sync

import uniffi.yuyue_core.Position
import uniffi.yuyue_core.Progress

/**
 * Pure decision helper for cross-device reading progress sync, shared by the e-book reader,
 * PDF reader, and audiobook player so every surface handles remote progress consistently.
 */
object ProgressSync {
    /** Stable key identifying a single remote progress snapshot for dismissal deduplication. */
    fun keyOf(p: Progress): String =
        "${p.device}:${p.at}:${p.position.section}:${p.position.sentence}"

    /**
     * Returns [latest] when another device holds a causally newer position (ordered by core's
     * HLC stamp, i.e. `!latest.thisDevice`) that differs from [currentPosition] and has not
     * already been dismissed by the user.
     */
    fun elsewhere(
        latest: Progress?,
        currentPosition: Position,
        dismissedKey: String?,
    ): Progress? {
        if (latest == null || latest.thisDevice) return null
        if (latest.position == currentPosition) return null
        if (dismissedKey != null && keyOf(latest) == dismissedKey) return null
        return latest
    }
}
