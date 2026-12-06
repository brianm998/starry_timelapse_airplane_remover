package com.star.desktop.ui.dialogs

import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.runComposeUiTest
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals

@OptIn(ExperimentalCoroutinesApi::class, ExperimentalTestApi::class)
class FreeSpacePollTest {
    @Test
    fun valueChangesAreShownAfterTheIntervalAndPollingStopsOnCancel() = runTest {
        var free = 100L
        var reads = 0
        val shown = mutableListOf<Long>()
        val job = launch { pollFreeSpace(FREE_SPACE_POLL_MS, { reads++; free }) { shown += it } }
        runCurrent()
        assertEquals(listOf(100L), shown)
        free = 500L
        advanceTimeBy(FREE_SPACE_POLL_MS - 1)
        assertEquals(listOf(100L), shown)
        advanceTimeBy(2)
        assertEquals(listOf(100L, 500L), shown)
        job.cancel()
        val readsAtClose = reads
        advanceTimeBy(FREE_SPACE_POLL_MS * 4)
        assertEquals(readsAtClose, reads)
    }

    @Test
    fun theDialogsPollEveryFifteenSecondsUnlessAHostSaysOtherwise() = runComposeUiTest {
        var seen = 0L
        setContent { seen = LocalFreeSpacePollMs.current }
        waitForIdle()
        assertEquals(15_000L, FREE_SPACE_POLL_MS)
        assertEquals(FREE_SPACE_POLL_MS, seen)
    }
}
