package com.star.desktop.ui.sequence.edit

import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performMouseInput
import androidx.compose.ui.test.runComposeUiTest
import androidx.compose.ui.unit.toSize
import com.star.desktop.domain.ToolType
import com.star.desktop.i18n.Strings
import com.star.desktop.ui.sequence.SequenceViewModel
import com.star.desktop.ui.theme.StarTheme
import com.star.proto.RemoveReason
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * The area-drag handler was keyed on the tool and canvas size only, so after a change of frame it still held the previous frame's view
 * model: a box dragged on the frame in view edited the one viewed before it.
 */
@OptIn(ExperimentalTestApi::class)
class AreaDragFrameChangeTest {
    private val daemon = FakeFrameDaemon().apply { releaseLabels.countDown() }

    @AfterTest fun tearDown() = daemon.close()

    private fun ComposeUiTest.awaitFrame(vm: SequenceViewModel, index: Int) {
        val frame = vm.frameVMFor(index)
        waitUntil(timeoutMillis = 5_000) { frame.labelMap.value != null && frame.info.value != null }
        waitForIdle()
    }

    /** The frame view on frame 0, with the drag handler already running there (it starts on the first pointer event). */
    private fun ComposeUiTest.showFirstFrame(vm: SequenceViewModel): SemanticsNodeInteraction {
        Strings.setOverride("en")
        setContent { StarTheme { FrameEditView(vm, Modifier.testTag("frame")) } }
        awaitFrame(vm, 0)
        assertEquals(ToolType.REMOVE, vm.tool.value)
        val view = onNodeWithTag("frame")
        view.performMouseInput { moveTo(at(vm, view, 10f, 10f)) }
        waitForIdle()
        return view
    }

    private fun at(vm: SequenceViewModel, view: SemanticsNodeInteraction, x: Float, y: Float): Offset =
        vm.transform.imageToCanvas(Offset(x, y), view.fetchSemanticsNode().size.toSize())

    /** Press outside the group and drag a box around it, without letting go. */
    private fun ComposeUiTest.startBox(vm: SequenceViewModel, view: SemanticsNodeInteraction) {
        val from = at(vm, view, 30f, 30f)
        val to = at(vm, view, 70f, 70f)
        view.performMouseInput {
            moveTo(from)
            press()
            moveTo(from + Offset(2f, 2f)) // the drag begins where it passes the slop
            moveTo(to)
        }
        waitForIdle()
    }

    private fun ComposeUiTest.dragBox(vm: SequenceViewModel, view: SemanticsNodeInteraction) {
        startBox(vm, view)
        view.performMouseInput { release() }
        waitForIdle()
    }

    @Test fun aBoxDraggedAfterAChangeOfFrameEditsTheFrameInView() = runComposeUiTest {
        val vm = daemon.sequence(frameCount = 2)
        val view = showFirstFrame(vm)

        vm.setCurrentIndex(1)
        awaitFrame(vm, 1)
        dragBox(vm, view)
        waitUntil(timeoutMillis = 5_000) { daemon.areaRequests.isNotEmpty() }

        assertEquals(listOf(1), daemon.areaRequests.map { it.startIndex }, "the box edited a frame other than the one in view")
        waitUntil(timeoutMillis = 5_000) { vm.frameVMFor(1).decisionFor(1) == RemoveReason.RR_USER_REMOVE }
        assertEquals(RemoveReason.RR_UNDECIDED, vm.frameVMFor(0).decisionFor(1), "the previous frame was edited")
        val box = daemon.areaRequests.single()
        assertTrue(box.startLocation.x < 40 && box.startLocation.y < 40, "the box starts inside the group: $box")
        assertTrue(box.endLocation.x > 59 && box.endLocation.y > 59, "the box ends inside the group: $box")
    }

    @Test fun aBoxHeldWhileTheFrameChangesEditsNeitherFrame() = runComposeUiTest {
        val vm = daemon.sequence(frameCount = 2)
        val view = showFirstFrame(vm)

        startBox(vm, view)
        vm.setCurrentIndex(1)
        awaitFrame(vm, 1)
        view.performMouseInput { release() }
        waitForIdle()
        // A whole box afterwards: once it has reached the daemon, anything the held one asked for has too.
        dragBox(vm, view)
        waitUntil(timeoutMillis = 5_000) { daemon.areaRequests.size >= 2 || daemon.areaRequests.any { it.startIndex == 1 } }

        assertEquals(listOf(1), daemon.areaRequests.map { it.startIndex }, "the box held across the change edited a frame")
    }
}
