package com.star.desktop.ui.sequence.edit

import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performMouseInput
import androidx.compose.ui.test.runComposeUiTest
import androidx.compose.ui.unit.toSize
import com.star.desktop.i18n.Strings
import com.star.desktop.ui.theme.StarTheme
import com.star.proto.RemoveReason
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/**
 * A frame's label map loads after its groups (and again after an invalidation). One that arrived while the mouse button was held
 * restarted the tap handler, and the click was silently dropped.
 */
@OptIn(ExperimentalTestApi::class)
class ClickWhileLoadingTest {
    private val daemon = FakeFrameDaemon()

    @AfterTest fun tearDown() = daemon.close()

    @Test fun aClickIsNotDroppedWhenTheLabelMapArrivesWhileTheButtonIsHeld() = runComposeUiTest {
        Strings.setOverride("en")
        val vm = daemon.sequence(frameCount = 1)
        val frame = vm.frameVMFor(0)
        setContent { StarTheme { FrameEditView(vm, Modifier.testTag("frame")) } }
        waitUntil(timeoutMillis = 5_000) { frame.groups.value.isNotEmpty() && frame.info.value != null }
        waitForIdle()
        assertNull(frame.labelMap.value, "the label map is meant to be still on its way")

        val view = onNodeWithTag("frame")
        val middle = vm.transform.imageToCanvas(Offset(50f, 50f), view.fetchSemanticsNode().size.toSize())
        view.performMouseInput { moveTo(middle); press() }
        waitForIdle()

        daemon.releaseLabels.countDown()
        waitUntil(timeoutMillis = 5_000) { frame.labelMap.value != null }
        waitForIdle()

        view.performMouseInput { release() }
        waitForIdle()
        assertEquals(RemoveReason.RR_USER_REMOVE, frame.decisionFor(1), "the click was dropped")
    }
}
