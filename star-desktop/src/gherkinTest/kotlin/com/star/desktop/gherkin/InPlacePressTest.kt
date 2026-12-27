package com.star.desktop.gherkin

import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.v2.runComposeUiTest
import androidx.compose.ui.unit.dp
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * A spot on the frame, above controls that grow as the pointer is sent: as when the loading line and a saving line wrap the bottom
 * controls, the frame view shrinks and everything drawn around its centre moves. The pointer must reach the spot where it was aimed.
 */
@OptIn(ExperimentalTestApi::class)
class InPlacePressTest {
    private val controls = mutableStateOf(40.dp)

    /** Where the button went down and came up, from the centre of the frame view as it was at each. */
    private val presses = mutableListOf<Offset>()
    private val releases = mutableListOf<Offset>()

    private fun ComposeUiTest.frameAboveControls() = setContent {
        Column(Modifier.fillMaxSize()) {
            Box(
                Modifier.weight(1f).fillMaxWidth().pointerInput(Unit) {
                    awaitEachGesture {
                        fun fromCentre(p: Offset) = p - Offset(size.width / 2f, size.height / 2f)
                        presses += fromCentre(awaitFirstDown().position)
                        waitForUpOrCancellation()?.let { releases += fromCentre(it.position) }
                    }
                },
            ) {
                Box(Modifier.align(Alignment.Center).offset(y = 50.dp).size(4.dp).testTag("spot"))
            }
            Spacer(Modifier.height(controls.value))
        }
    }

    private fun ComposeUiTest.assertAt(expected: Offset, actual: Offset) {
        val off = with(density) { actual - Offset(0f, 50.dp.toPx()) } - expected
        assertTrue(off.getDistance() <= 2f, "the pointer was $off from where it was aimed")
    }

    @Test
    fun aClickReachesTheSpotThoughTheViewResizesAsItIsSent() = runComposeUiTest {
        frameAboveControls()
        pointerInPlace("spot") {
            controls.value = 70.dp
            listOf(center)
        }
        assertEquals(1, presses.size)
        assertEquals(1, releases.size)
        assertAt(Offset.Zero, presses[0])
        assertAt(Offset.Zero, releases[0])
        assertTrue(mainClock.autoAdvance, "the clock is left running")
    }

    @Test
    fun aDragStartsAndEndsWhereItWasAimed() = runComposeUiTest {
        frameAboveControls()
        pointerInPlace("spot") {
            controls.value = 70.dp
            listOf(center + Offset(-20f, -10f), center, center + Offset(20f, 10f))
        }
        assertAt(Offset(-20f, -10f), presses.single())
        assertAt(Offset(20f, 10f), releases.single())
    }

    @Test
    fun theNextClickAimsAtWhereTheSpotHasMovedTo() = runComposeUiTest {
        frameAboveControls()
        pointerInPlace("spot") { listOf(center) }
        controls.value = 70.dp
        pointerInPlace("spot") { listOf(center) }
        assertEquals(2, presses.size)
        presses.forEach { assertAt(Offset.Zero, it) }
    }

    /** The app's state changes on its own threads all the time it is running: a stopped clock must not wait for them to stop. */
    @Test
    fun stateWrittenFromAnotherThreadDoesNotHoldTheClickUp() = runComposeUiTest {
        frameAboveControls()
        val writing = AtomicBoolean(true)
        val writer = thread {
            var tall = false
            while (writing.get()) {
                tall = !tall
                controls.value = if (tall) 70.dp else 40.dp
                Thread.sleep(1)
            }
        }
        try {
            repeat(100) { pointerInPlace("spot") { listOf(center) } }
        } finally {
            writing.set(false)
            writer.join()
        }
        assertEquals(100, releases.size)
        releases.forEach { assertAt(Offset.Zero, it) }
    }
}
