package com.star.desktop.domain

/** The largest value the neighbor-frame fields take, the same as the gui's `Config.neighborFrameMax(frameCount:)` (pinned in constants.json). */
object NeighborFrames {
    const val MAX = 1000

    fun max(frameCount: Int): Int = (frameCount - 1).coerceIn(1, MAX)
}
