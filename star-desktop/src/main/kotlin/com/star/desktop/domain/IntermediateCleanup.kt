package com.star.desktop.domain

import com.star.proto.CleanupEstimateResponse
import com.star.proto.InspectConfigResponse
import com.star.proto.SequenceProgress

/**
 * "Delete the intermediate files? Frees N GB": asked after a video render succeeds (macOS `CleanupPrompt`). [bytes] is what
 * `Cleanup.Run` would free; [removesFrames] says the output and extracted frames are among it (a video source), which the prompt
 * spells out because the sequence can then no longer be opened, only the video imported again.
 */
data class CleanupPrompt(val videoPath: String, val bytes: Long, val removesFrames: Boolean) {
    val sizeText: String get() = VideoImport.formatBytes(bytes)

    companion object {
        fun of(videoPath: String, estimate: CleanupEstimateResponse) = CleanupPrompt(videoPath, estimate.bytes, estimate.removesFrames)

        /** Whether a written video may be followed by the question: not when the user said not to, nor when it left frames out. */
        fun mayFollow(missingFrames: Int, skipped: Boolean): Boolean = !skipped && missingFrames == 0

        /** Whether to ask at all: not when the user said not to, and not when there is nothing to free. */
        fun shouldAsk(skipped: Boolean, estimate: CleanupEstimateResponse): Boolean = !skipped && estimate.bytes > 0
    }
}

/**
 * What the render dialog's Reveal and Dismiss do once the video is written, and whether a Delete came first (macOS `AfterRender`).
 * [deleted]: a Delete finished, so the sequence's session is gone and closing the dialog closes the sequence.
 */
data class AfterRender(val deleted: Boolean, val videoPath: String?) {
    /** The folders are gone, so closing the dialog closes the sequence. */
    val closesSequence: Boolean get() = deleted
    /** The video itself is always what Reveal shows. */
    val revealPath: String? get() = videoPath
    /** Revealed only once the sequence has closed, or the screen change takes the file manager from the front. */
    val revealsAfterClose: Boolean get() = deleted
    /** The cleaned-up panel is for opening a cleaned-up config later, never straight after Delete. */
    val showsCleanedUpPanel: Boolean get() = false
}

/** A sequence whose config says its frames were deleted after rendering, shown in place of opening it (macOS `CleanedUpSequenceView`). */
data class CleanedUpSequence(val configPath: String, val inspect: InspectConfigResponse) {
    /** The reopen panel's input: only the name and the two flags mean anything for a sequence that cannot be opened. */
    val progress: SequenceProgress get() = SequenceProgress.newBuilder()
        .setSequenceName(inspect.sequenceName)
        .setIntermediateDataDeleted(true)
        .setFramesMissing(true)
        .build()

    val sourceVideoPath: String? get() = inspect.sourceVideoPath.takeIf { it.isNotEmpty() }
    val canImportAgain: Boolean get() = sourceVideoPath != null && inspect.sourceVideoExists

    companion object {
        /** Null unless the frames are gone: a sequence that only lost its working files opens as usual, with a banner. */
        fun of(configPath: String, inspect: InspectConfigResponse): CleanedUpSequence? =
            if (inspect.intermediateDataDeleted && inspect.framesMissing) CleanedUpSequence(configPath, inspect) else null
    }
}

/**
 * The features that read the temp working files a cleanup deletes (alignments, outlier groups, previews, horizon references). With
 * `Config.intermediateDataDeleted` set they are off, and say why, instead of failing on files that are not there. Running the
 * sequence again makes the files again and turns them back on. macOS `WorkingFilesGate`.
 */
enum class WorkingFilesFeature {
    OUTLIER_TOOLS, OUTLIER_WINDOW, ALIGNMENT_WINDOW, FRAME_REPROCESS, HORIZON_REFINEMENT, DECISION_TREE;

    fun isAvailable(workingFilesGone: Boolean): Boolean = !workingFilesGone
}
