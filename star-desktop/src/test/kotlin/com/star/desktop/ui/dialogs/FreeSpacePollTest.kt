package com.star.desktop.ui.dialogs

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals

@OptIn(ExperimentalCoroutinesApi::class)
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
}
