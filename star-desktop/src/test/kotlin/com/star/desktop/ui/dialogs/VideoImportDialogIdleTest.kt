package com.star.desktop.ui.dialogs

import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.runComposeUiTest
import kotlin.test.Test
import kotlin.test.fail

/**
 * Composing the video import dialog reaches idle (ticket #1563: the Gherkin desktop runner hung in setContent with the test clock never
 * idle). The compose runs on a thread of its own so a never-idle clock fails the test after a minute instead of hanging the suite.
 */
@OptIn(ExperimentalTestApi::class)
class VideoImportDialogIdleTest {
    @Test
    fun dialogReachesIdleAndShowsImportButton() {
        var failure: Throwable? = null
        val worker = Thread {
            try {
                runComposeUiTest {
                    setContent { VideoImportDialog("/x/a.mp4", probe = { null }, onImport = {}, onCancel = {}) }
                    onNodeWithTag("videoimport.import").assertExists()
                }
            } catch (e: Throwable) {
                failure = e
            }
        }
        worker.isDaemon = true
        worker.start()
        worker.join(60_000)
        if (worker.isAlive) fail("VideoImportDialog never reached idle within 60 s")
        failure?.let { throw it }
    }
}
