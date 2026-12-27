package com.star.desktop.gherkin

import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.v2.runComposeUiTest
import com.star.desktop.i18n.Strings
import com.star.desktop.ui.dialogs.VideoImportDialog
import com.star.desktop.ui.theme.StarTheme
import com.star.proto.ProbeVideoResponse
import kotlinx.coroutines.CompletableDeferred
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * What the runner reads of the video import dialog before it presses Import.
 *
 *     ./gradlew gherkinTest --tests '*VideoImportControlsTest*'
 */
@OptIn(ExperimentalTestApi::class)
class VideoImportControlsTest {
    private fun check(answer: ProbeVideoResponse, onByDefault: Boolean) = runComposeUiTest {
        Strings.setOverride("en")
        val probe = CompletableDeferred<ProbeVideoResponse>()
        setContent { StarTheme { VideoImportDialog("/tmp/video.mp4", probe = { probe.await() }, onImport = {}, onCancel = {}, freeSpacePollMs = com.star.desktop.ui.dialogs.FREE_SPACE_READ_ONCE) } }
        waitForIdle()
        assertFalse(videoProbeAnswered(), "the probe has not answered")
        assertFalse(videoBackgroundOn())

        probe.complete(answer)
        waitUntil(timeoutMillis = 5_000) { videoProbeAnswered() }
        waitForIdle()
        assertTrue(videoBackgroundOn() == onByDefault, "the probe's answer sets the box's default")

        if (!onByDefault) {
            onNodeWithTag("videoimport.background").performSemanticsAction(SemanticsActions.OnClick)
            waitForIdle()
            assertTrue(videoBackgroundOn(), "a click on the row turns the box on")
        }
    }

    private val known = ProbeVideoResponse.newBuilder().setKnown(true).setFrameCount(19).setWidth(100).setHeight(100)

    @Test fun aVideoWithoutCheapSeekingLeavesTheBoxOff() = check(known.setSeekable(false).build(), onByDefault = false)

    @Test fun aSeekableVideoTurnsTheBoxOn() = check(known.setSeekable(true).build(), onByDefault = true)

    @Test fun aVideoTheProbeCannotReadStillCountsAsAnswered() = check(ProbeVideoResponse.getDefaultInstance(), onByDefault = false)
}
