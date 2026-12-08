package com.star.desktop.domain

import com.star.proto.CleanupEstimateResponse
import com.star.proto.InspectConfigResponse
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class IntermediateCleanupTest {
    private fun estimate(bytes: Long, frames: Boolean = true) = CleanupEstimateResponse.newBuilder().setBytes(bytes).setRemovesFrames(frames).build()

    @Test fun thePromptCarriesTheEstimateAndSaysItInGigabytes() {
        val prompt = CleanupPrompt.of("/v/out.mov", estimate(3L * 1024 * 1024 * 1024 + 512L * 1024 * 1024))
        assertEquals("/v/out.mov", prompt.videoPath)
        assertEquals("3.5GB", prompt.sizeText)
        assertTrue(prompt.removesFrames)
    }

    @Test fun nothingIsAskedWhenTheUserSaidNotToOrThereIsNothingToFree() {
        assertTrue(CleanupPrompt.shouldAsk(skipped = false, estimate = estimate(10)))
        assertFalse(CleanupPrompt.shouldAsk(skipped = true, estimate = estimate(10)))
        assertFalse(CleanupPrompt.shouldAsk(skipped = false, estimate = estimate(0)))
    }

    private fun inspect(deleted: Boolean, missing: Boolean, video: String = "/v/clip.mov", exists: Boolean = true) =
        InspectConfigResponse.newBuilder().setIntermediateDataDeleted(deleted).setFramesMissing(missing)
            .setSequenceName("clip").setSourceVideoPath(video).setSourceVideoExists(exists).build()

    @Test fun onlyAConfigWhoseFramesWentIsShownAsCleanedUp() {
        assertNull(CleanedUpSequence.of("/c/config.json", inspect(deleted = false, missing = false)))
        assertNull(CleanedUpSequence.of("/c/config.json", inspect(deleted = true, missing = false)), "an image sequence still opens")
        val cleaned = assertNotNull(CleanedUpSequence.of("/c/config.json", inspect(deleted = true, missing = true)))
        assertTrue(cleaned.progress.framesMissing)
        assertEquals("clip", cleaned.progress.sequenceName)
        assertEquals(ReopenVerdict.CLEANED, ReopenVerdict.of(cleaned.progress))
    }

    @Test fun theVideoCanBeImportedAgainOnlyWhileItIsThere() {
        assertTrue(CleanedUpSequence.of("/c", inspect(true, true))!!.canImportAgain)
        assertFalse(CleanedUpSequence.of("/c", inspect(true, true, exists = false))!!.canImportAgain)
        assertFalse(CleanedUpSequence.of("/c", inspect(true, true, video = ""))!!.canImportAgain)
    }

    @Test fun everyFeatureThatReadsWorkingFilesIsOffOnceTheyAreGone() {
        for (feature in WorkingFilesFeature.values()) {
            assertFalse(feature.isAvailable(workingFilesGone = true), "$feature")
            assertTrue(feature.isAvailable(workingFilesGone = false), "$feature")
        }
        assertEquals(6, WorkingFilesFeature.values().size, "the list in docs/decisions/1510-cleanup-after-render.md")
    }

    @Test fun everyNewWordingIsInTheCatalogue() {
        com.star.desktop.i18n.Strings.setOverride("en")
        try {
            for (key in listOf(
                "ui.delete_intermediate_files", "ui.delete_intermediate_files_frees", "ui.delete_intermediate_files_frames", "ui.delete",
                "ui.keep_the_files_and_stop_asking_after_a_render", "ui.offer_to_delete_intermediate_files",
                "ui.offer_to_delete_intermediate_files_help", "ui.intermediate_files_delete_failed", "ui.frames_deleted_after_rendering",
                "ui.frames_deleted_after_rendering_detail", "ui.working_files_deleted_after_rendering", "ui.reveal_video",
                "ui.import_video_again", "ui.the_original_video_is_missing",
            )) {
                assertFalse(com.star.desktop.i18n.localized(key) == key, "$key is not in the catalogue")
            }
        } finally {
            com.star.desktop.i18n.Strings.setOverride(null)
        }
    }

    @Test
    fun afterADeleteClosingClosesTheSequenceAndRevealsTheVideoAfterwardsWithNoPanel() {
        val deleted = AfterRender(deleted = true, videoPath = "/out/v.mov")
        assertTrue(deleted.closesSequence)
        assertTrue(deleted.revealsAfterClose)
        assertEquals("/out/v.mov", deleted.revealPath)
        assertFalse(deleted.showsCleanedUpPanel)
    }

    @Test
    fun withoutADeleteNothingCloses() {
        val kept = AfterRender(deleted = false, videoPath = "/out/v.mov")
        assertFalse(kept.closesSequence)
        assertFalse(kept.revealsAfterClose)
        assertEquals("/out/v.mov", kept.revealPath)
        assertFalse(kept.showsCleanedUpPanel)
    }
}
