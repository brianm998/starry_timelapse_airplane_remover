package com.star.desktop.domain

/** The scan behind fast advancement (macOS `ImageSequenceViewModel.fastAdvanceStop`). */
object FastAdvance {
    /**
     * Walk from [start] towards one end and return the first frame [skips] does not pass over, or the last frame reached when the end
     * comes first (null when that is [start]). Returns null, moving nothing, as soon as [stillWanted] is false before or after a [skips] call.
     */
    suspend fun stop(
        start: Int,
        forward: Boolean,
        frameCount: Int,
        skips: suspend (Int) -> Boolean,
        stillWanted: () -> Boolean,
    ): Int? {
        var index = start
        while (true) {
            val next = if (forward) index + 1 else index - 1
            if (next < 0 || next >= frameCount) return if (index != start) index else null
            if (!stillWanted()) return null
            val skipped = skips(next)
            if (!stillWanted()) return null
            index = next
            if (!skipped) return index
        }
    }
}
