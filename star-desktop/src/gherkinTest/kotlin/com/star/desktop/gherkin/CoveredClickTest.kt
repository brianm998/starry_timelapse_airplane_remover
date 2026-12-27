package com.star.desktop.gherkin

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.v2.runComposeUiTest
import androidx.compose.ui.unit.dp
import com.star.desktop.ui.components.modalScrim
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * The runner holds a pointer click back while a dialog's scrim is over the control.
 *
 *     ./gradlew gherkinTest --tests '*CoveredClickTest*'
 */
@OptIn(ExperimentalTestApi::class)
class CoveredClickTest {
    /** A control with [scrims] dialogs' worth of full-window layer over it, each holding a control of its own. */
    private fun check(scrim: @androidx.compose.runtime.Composable () -> Modifier) = runComposeUiTest {
        var open by mutableStateOf(true)
        var clicks = 0
        setContent {
            Box(Modifier.fillMaxSize()) {
                Box(Modifier.size(50.dp).testTag("behind").clickable { clicks++ })
                if (open) {
                    Box(Modifier.fillMaxSize().then(scrim()), contentAlignment = Alignment.Center) {
                        Box(Modifier.size(50.dp).testTag("inside").clickable {})
                    }
                }
            }
        }
        assertTrue(coveredByScrim("behind"), "the dialog is over it")
        assertFalse(coveredByScrim("inside"), "a control of the dialog is not covered by the dialog")
        onNodeWithTag("behind").performClick()
        waitForIdle()
        assertEquals(0, clicks, "a pointer click on a covered control does not reach it")

        open = false
        waitForIdle()
        assertFalse(coveredByScrim("behind"), "the dialog has gone")
        onNodeWithTag("behind").performClick()
        waitForIdle()
        assertEquals(1, clicks)
    }

    @Test fun aModalScrimCovers() = check { Modifier.modalScrim() }

    /** The settings sheet and the processing modal. */
    @Test fun aDisabledClickableCovers() = check { Modifier.clickable(enabled = false) {} }
}
