package com.star.desktop.domain

import com.star.desktop.i18n.localized
import com.star.proto.FrameViewMode

/** The images the pipeline keeps for a frame, and how the left panel's "Show" list offers them (macOS `FrameViewMode`). */
object ViewModes {
    /** Every mode, in macOS's order. */
    val all: List<FrameViewMode> = listOf(
        FrameViewMode.VIEW_ORIGINAL, FrameViewMode.VIEW_HORIZON, FrameViewMode.VIEW_MERGED_HORIZON, FrameViewMode.VIEW_USER_HORIZON,
        FrameViewMode.VIEW_CONSENSUS_HORIZON,
        FrameViewMode.VIEW_STAR_ALIGNED, FrameViewMode.VIEW_FAILED_STAR_ALIGNED, FrameViewMode.VIEW_EARTH_ALIGNED, FrameViewMode.VIEW_FAILED_EARTH_ALIGNED,
        FrameViewMode.VIEW_SUBTRACTION, FrameViewMode.VIEW_BLOBS, FrameViewMode.VIEW_VALIDATION, FrameViewMode.VIEW_REMOVE_MASK,
        FrameViewMode.VIEW_AUTO_PROCESSED, FrameViewMode.VIEW_AUTO_SELECTIVE_PROCESSED, FrameViewMode.VIEW_SELECTIVE_PROCESSED,
        FrameViewMode.VIEW_DIRTY_PROCESSED,
        FrameViewMode.VIEW_PROCESSED,
    )

    /** The few worth a place in the list until it is expanded. */
    private val BASIC = setOf(FrameViewMode.VIEW_ORIGINAL, FrameViewMode.VIEW_PROCESSED, FrameViewMode.VIEW_USER_HORIZON)

    /** The modes to list: those the frame has an image of, all of them or, collapsed, only the basic ones. */
    fun shown(available: Collection<FrameViewMode>, expanded: Boolean): List<FrameViewMode> =
        all.filter { it in available && (expanded || it in BASIC) }

    /**
     * The grid's "Show" list (macOS `GridLeftPanel.visibleModes`): the original and the final frame always, then every other mode there is
     * an image of. It was a fixed four, which never offered the aligned images, the horizon lines or the masks.
     */
    fun gridShown(available: Collection<FrameViewMode>): List<FrameViewMode> =
        all.filter { it == FrameViewMode.VIEW_ORIGINAL || it == FrameViewMode.VIEW_PROCESSED || it in available }

    /** The mode's macOS case name (`FrameViewMode.rawValue`), which the grid's `grid.show.<name>` test tags use. */
    internal fun name(mode: FrameViewMode): String? = key(mode)?.removePrefix("view_mode.")

    /** The catalogue entry for the mode's name (`view_mode.<macOS case name>`). */
    private fun key(mode: FrameViewMode): String? = when (mode) {
        FrameViewMode.VIEW_ORIGINAL -> "view_mode.original"
        FrameViewMode.VIEW_HORIZON -> "view_mode.horizon"
        FrameViewMode.VIEW_MERGED_HORIZON -> "view_mode.mergedHorizon"
        FrameViewMode.VIEW_USER_HORIZON -> "view_mode.userHorizon"
        FrameViewMode.VIEW_CONSENSUS_HORIZON -> "view_mode.consensusHorizon"
        FrameViewMode.VIEW_STAR_ALIGNED -> "view_mode.starAligned"
        FrameViewMode.VIEW_FAILED_STAR_ALIGNED -> "view_mode.failedStarAligned"
        FrameViewMode.VIEW_EARTH_ALIGNED -> "view_mode.earthAligned"
        FrameViewMode.VIEW_FAILED_EARTH_ALIGNED -> "view_mode.failedEarthAligned"
        FrameViewMode.VIEW_SUBTRACTION -> "view_mode.subtraction"
        FrameViewMode.VIEW_BLOBS -> "view_mode.blobs"
        FrameViewMode.VIEW_VALIDATION -> "view_mode.validation"
        FrameViewMode.VIEW_REMOVE_MASK -> "view_mode.removeMask"
        FrameViewMode.VIEW_AUTO_PROCESSED -> "view_mode.autoProcessed"
        FrameViewMode.VIEW_AUTO_SELECTIVE_PROCESSED -> "view_mode.autoSelectiveProcessed"
        FrameViewMode.VIEW_SELECTIVE_PROCESSED -> "view_mode.selectiveProcessed"
        FrameViewMode.VIEW_DIRTY_PROCESSED -> "view_mode.dirtyProcessed"
        FrameViewMode.VIEW_PROCESSED -> "view_mode.final"
        FrameViewMode.UNRECOGNIZED -> null
    }

    /** The mode's name in the user's language ("final processed frame"). */
    fun longName(mode: FrameViewMode): String = key(mode)?.let { localized(it) } ?: ""
}
