package com.star.desktop.ui.dialogs

import com.star.desktop.i18n.localized
import com.star.proto.ProgressEvent
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * What the Render Video dialog says when the video is written. It asks the daemon for no path, so
 * the daemon names the file and tells the dialog where it went, and that is all the user has to
 * find the video by.
 */
class RenderVideoDialogTest {
    @kotlin.test.BeforeTest fun english() = com.star.desktop.i18n.Strings.setOverride("en")
    @kotlin.test.AfterTest fun systemLanguage() = com.star.desktop.i18n.Strings.setOverride(null)


    @Test
    fun theStatusNamesTheFileTheDaemonSaidItWrote() {
        val path = "/Users/someone/Movies/night sky-star-v-0_11_5.mov"

        val status = renderedStatus(path)

        assertTrue(status.contains("night sky-star-v-0_11_5.mov"), "the status does not name the file: $status")
        assertTrue(!status.contains("/Users/someone"), "the folder is for the reveal button, not for the sentence: $status")
    }

    /** The sentence comes from the catalogue the Mac app's dialog uses, not from a copy made here. */
    @Test
    fun theStatusIsTheCataloguesSentenceSoItReadsInTheUsersLanguage() {
        assertEquals(localized("ui.successfully_rendered", "x.mov"), renderedStatus("/some/where/x.mov"))
    }

    /** An engine older than the event never says where: the dialog still names the file it asked for. */
    @Test
    fun theStatusNamesTheRequestedFileWhenTheDaemonDidNotSayWhere() {
        assertEquals(localized("ui.successfully_rendered", "y.mov"), renderedStatus(null, "y.mov"))
        assertEquals(localized("ui.successfully_rendered", "y.mov"), renderedStatus("", "y.mov"))
    }

    @Test
    fun withNoNameAtAllItIsJustDone() {
        assertEquals(localized("ui.done"), renderedStatus(null))
    }

    /** A Mac has a Finder, and the catalogue says so in every language; the others have none. */
    @Test
    fun theRevealButtonSaysFinderOnAMacAndFolderElsewhere() {
        assertEquals(localized("ui.reveal_in_finder"), revealLabel("Mac OS X"))
        assertEquals(localized("ui.show_in_folder"), revealLabel("Windows 11"))
        assertEquals(localized("ui.show_in_folder"), revealLabel("Linux"))
    }

    /** The two labels have to be told apart, or the test above would pass for any key that is missing. */
    @Test
    fun bothRevealLabelsExistAndDiffer() {
        val finder = localized("ui.reveal_in_finder")
        val folder = localized("ui.show_in_folder")

        assertTrue(finder != "ui.reveal_in_finder", "the catalogue has no ui.reveal_in_finder")
        assertTrue(folder != "ui.show_in_folder", "the catalogue has no ui.show_in_folder")
        assertTrue(finder != folder, "$finder / $folder")
    }

    /**
     * The bytes stard sends, spelt out: its own test (ExportVideoSettingsTests) asserts it produces
     * exactly these, so the two clients cannot drift apart on the field numbers without a test of
     * one of them failing. `3A 08` is field 7 (`video_exported`) holding 8 bytes; `0A 06` is
     * field 1 (the path) of 6.
     */
    @Test
    fun theDialogReadsTheEventStardSends() {
        val sent = byteArrayOf(0x3A, 0x08, 0x0A, 0x06, 0x2F, 0x78, 0x2E, 0x6D, 0x6F, 0x76)

        val event = ProgressEvent.parseFrom(sent)

        assertEquals(ProgressEvent.KindCase.VIDEO_EXPORTED, event.kindCase)
        assertEquals("/x.mov", event.videoExported.outputVideoPath)
    }

    /** While a Delete runs the dialog says so, with no Dismiss; afterwards the success view is back. */
    @OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)
    @Test
    fun theDeletingViewShowsWhileItDeletesAndTheSuccessViewAfter() = androidx.compose.ui.test.runDesktopComposeUiTest {
        val state = com.star.desktop.domain.RenderState.Succeeded("v.mov", "/out/v.mov")
        var deleting by androidx.compose.runtime.mutableStateOf(true)
        setContent { androidx.compose.foundation.layout.Column { AfterRenderView(state, deleting, true, {}, {}) } }

        onNodeWithTag("render.deleting").assertExists()
        onNodeWithTag("render.done").assertDoesNotExist()
        onNodeWithText(localized("ui.dismiss")).assertDoesNotExist()

        deleting = false
        waitForIdle()

        onNodeWithTag("render.deleting").assertDoesNotExist()
        onNodeWithTag("render.done").assertExists()
        onNodeWithText(localized("ui.dismiss")).assertExists()
    }

    /** A video that left frames out says how many, and is followed by no question about deleting anything. */
    @OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)
    @Test
    fun aVideoWithFramesLeftOutSaysHowManyAndOffersNoCleanup() = androidx.compose.ui.test.runDesktopComposeUiTest {
        val state = com.star.desktop.domain.RenderState.Succeeded("v.mov", "/out/v.mov", missingFrames = 2, totalFrames = 30)
        setContent { androidx.compose.foundation.layout.Column { AfterRenderView(state, false, false, {}, {}) } }

        onNodeWithTag("render.left_out").assertExists()
        onNodeWithText(localized("ui.render_video_frames_left_out", 2, 30)).assertExists()
        assertTrue(!com.star.desktop.domain.CleanupPrompt.mayFollow(missingFrames = 2, skipped = false))
        assertTrue(com.star.desktop.domain.CleanupPrompt.mayFollow(missingFrames = 0, skipped = false))
    }

    @OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)
    @Test
    fun aCompleteVideoSaysNothingAboutFrames() = androidx.compose.ui.test.runDesktopComposeUiTest {
        val state = com.star.desktop.domain.RenderState.Succeeded("v.mov", "/out/v.mov", missingFrames = 0, totalFrames = 30)
        setContent { androidx.compose.foundation.layout.Column { AfterRenderView(state, false, false, {}, {}) } }

        onNodeWithTag("render.left_out").assertDoesNotExist()
    }

    @OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)
    @Test
    fun revealAfterADeleteClosesFirstAndPassesTheVideo() = androidx.compose.ui.test.runDesktopComposeUiTest {
        val state = com.star.desktop.domain.RenderState.Succeeded("v.mov", "/out/v.mov")
        var revealed: String? = null
        setContent { androidx.compose.foundation.layout.Column { AfterRenderView(state, false, true, {}, { revealed = it }) } }

        onNodeWithText(revealLabel()).performClick()

        assertEquals("/out/v.mov", revealed)
    }

    /** While edited frames are being saved the dialog says how many, can still be cancelled, and then counts frames encoded (#4533). */
    @OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)
    @Test
    fun theWaitForEditedFramesSaysHowManyAndCanBeCancelled() = androidx.compose.ui.test.runDesktopComposeUiTest {
        var state by androidx.compose.runtime.mutableStateOf(com.star.desktop.domain.RenderState.Rendering("v.mov", 1, 3, savingEdits = 2))
        var cancelled = false
        setContent { androidx.compose.foundation.layout.Column { RenderingView(state) { cancelled = true } } }

        onNodeWithText(localized("ui.saving_n_edited_frames", 2)).assertExists()
        onNodeWithTag("render.cancel").performClick()
        assertTrue(cancelled)

        state = com.star.desktop.domain.RenderState.Rendering("v.mov", 5, 30)
        waitForIdle()

        onNodeWithTag("render.saving").assertDoesNotExist()
        onNodeWithText(localized("ui.frame_n_of_m", 5, 30)).assertExists()
    }

    @Test
    fun theEncodingEventCarriesHowManyFramesAreStillSaving() {
        val sent = com.star.proto.IoProgress.newBuilder().setSavingEdits(2).build().toByteArray()

        // field 4, as stard writes it
        assertEquals(listOf<Byte>(0x20, 0x02), sent.toList())
    }
}
