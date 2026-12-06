package com.star.desktop.ui.dialogs

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.Test
import kotlin.test.fail

/**
 * Composing the sequence location dialog under the provided read-once poll (#1741) reaches idle (ticket #1563: the Gherkin desktop runner hung in setContent with the test clock never
 * idle: the 15 s free-space poll's delay is skipped by the auto-advancing test clock, so it re-reads forever; tests pass a huge interval). The compose runs on a thread of its own so a never-idle clock fails the test after a minute instead of hanging the suite.
 */
@OptIn(ExperimentalTestApi::class)
class SequenceLocationDialogIdleTest {
    @Test
    fun dialogReachesIdleWhenTheHostProvidesReadOnce() {
        var failure: Throwable? = null
        val worker = Thread {
            try {
                runComposeUiTest {
                    setContent {
                        CompositionLocalProvider(LocalFreeSpacePollMs provides FREE_SPACE_READ_ONCE) { SequenceLocationDialog("/x", onOpen = {}, onCancel = {}) }
                    }
                    waitForIdle()
                }
            } catch (e: Throwable) {
                failure = e
            }
        }
        worker.isDaemon = true
        worker.start()
        worker.join(60_000)
        if (worker.isAlive) {
            Thread.getAllStackTraces().forEach { (th, st) -> System.err.println("THREAD ${th.name}\n" + st.take(25).joinToString("\n")) }
            fail("SequenceLocationDialog never reached idle within 60 s")
        }
        failure?.let { throw it }
    }
}
