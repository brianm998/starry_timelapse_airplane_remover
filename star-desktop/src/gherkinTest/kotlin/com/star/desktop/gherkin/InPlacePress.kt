package com.star.desktop.gherkin

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.MouseButton
import androidx.compose.ui.test.MouseInjectionScope
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.performMouseInput

/**
 * Presses on [id], goes through the positions [path] gives and lets go, with the frame view held as it was when they were worked out.
 *
 * The positions are relative to the node as it is laid out when [path] runs. The controls under the frame view change height with what the
 * app is doing (loading and saving lines, counts), which moves everything drawn around the view's centre; `click()` lets a frame pass before
 * the button goes down, so such a change could move the target out from under it. Here the test clock is stopped and every event is sent at
 * one time, so nothing is recomposed or laid out between working the positions out and letting go.
 */
@OptIn(ExperimentalTestApi::class)
fun ComposeUiTest.pointerInPlace(id: String, button: MouseButton = MouseButton.Primary, path: MouseInjectionScope.() -> List<Offset>) {
    waitForIdle()
    val autoAdvance = mainClock.autoAdvance
    mainClock.autoAdvance = false
    try {
        onAllNodes(hasTestTag(id))[0].performMouseInput {
            val points = path()
            moveTo(points.first(), delayMillis = 0)
            press(button)
            points.drop(1).forEach { moveTo(it, delayMillis = 0) }
            release(button)
        }
    } finally {
        mainClock.autoAdvance = autoAdvance
    }
    waitForIdle()
}
