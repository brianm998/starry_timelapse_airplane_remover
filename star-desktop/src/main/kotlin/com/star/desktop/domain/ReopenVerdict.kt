package com.star.desktop.domain

import com.star.desktop.ui.components.StarArt
import com.star.proto.SequenceProgress

/** The buttons along the bottom of the reopen panel (macOS `SequenceProgressAction`), and the tag a test or a Gherkin step finds each by. */
enum class SequenceProgressButton(val testTag: String?) {
    CLOSE("sequenceprogress.close"),
    SETTINGS("sequenceprogress.settings"),

    /** The verdict's one action: Render Video, or Start/Finish Processing. */
    ACTION(null),

    /** A cleaned-up sequence: show the video the frames came from in the file manager. */
    REVEAL_VIDEO("sequenceprogress.revealvideo"),

    /** A cleaned-up sequence from a video: import that video again. */
    REIMPORT_VIDEO("sequenceprogress.reimportvideo"),
}

/**
 * What the panel shown when a sequence is reopened says about it, and the one thing it offers to do about it (macOS `SequenceProgressPanel`).
 * The facts it turns on, whether every frame is written, whether what is on disk will be made again, and whether nothing at all was done, are the daemon's call (they come with the
 * survey), so this is only the choice of words and button.
 */
enum class ReopenVerdict(val statusKey: String, val actionKey: String, val actionHelpKey: String, val art: StarArt) {
    /** Every frame has its output written: the one thing left is the video. */
    COMPLETE("ui.processing_complete", "ui.render_video", "ui.render_all_frames_of_this_sequence_with", StarArt.ART_DONE),

    /** Nothing has been done to the sequence yet. */
    UNTOUCHED("ui.this_sequence_has_not_been_processed_yet", "ui.start_processing", "ui.process_the_frames_that_are_not_finished", StarArt.ART_REVIEW),

    /** Work on disk was made by other settings or an older star, so the next run makes it again: the same button, with the reason. */
    REBUILD("ui.this_sequence_needs_rebuilding", "ui.finish_processing", "ui.process_the_frames_that_are_not_finished", StarArt.ART_REBUILDING),

    /** Some of the work is done; the same button, said as finishing it. */
    PARTIAL("ui.this_sequence_is_partly_processed", "ui.finish_processing", "ui.process_the_frames_that_are_not_finished", StarArt.ART_REVIEW),

    /**
     * The frames were deleted after rendering: there is no sequence to open, so nothing here can run or render. Close, and for a video that is
     * still where it was, Reveal Video and Import Video Again. No ACTION, and no Settings (they would change a sequence that cannot be processed).
     */
    CLEANED("ui.frames_deleted_after_rendering", "ui.import_video_again", "ui.frames_deleted_after_rendering_detail", StarArt.ART_DONE),
    ;

    /** Whether the action is a render rather than a run: offering a render of a sequence with unwritten frames would offer a video with holes in it. */
    val rendersVideo: Boolean get() = this == COMPLETE

    /**
     * The footer, left to right: a way out, Settings, then the action (macOS `SequenceProgressPanel.footerActions`). Settings is there in every
     * state, so the settings can be changed before a partly processed run is finished as well as before a finished one is rendered.
     */
    val footer: List<SequenceProgressButton> get() =
        if (this == CLEANED) footerWhenCleaned(sourceVideoExists = true)
        else listOf(SequenceProgressButton.CLOSE, SequenceProgressButton.SETTINGS, SequenceProgressButton.ACTION)

    /** The cleaned-up footer: Close always, the video's buttons only when there is a video to show or import again. */
    fun footerWhenCleaned(sourceVideoExists: Boolean): List<SequenceProgressButton> =
        listOf(SequenceProgressButton.CLOSE) +
            if (sourceVideoExists) listOf(SequenceProgressButton.REVEAL_VIDEO, SequenceProgressButton.REIMPORT_VIDEO) else emptyList()

    companion object {
        fun of(progress: SequenceProgress): ReopenVerdict = when {
            progress.framesMissing -> CLEANED
            progress.isComplete -> COMPLETE
            progress.needsRebuild -> REBUILD
            progress.isUntouched -> UNTOUCHED
            else -> PARTIAL
        }
    }
}
