package com.star.desktop.domain

import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class FastAdvanceTest {
    private fun stop(start: Int, forward: Boolean, count: Int, wanted: () -> Boolean = { true }, skips: (Int) -> Boolean) =
        runBlocking { FastAdvance.stop(start, forward, count, { skips(it) }, wanted) }

    @Test fun stopsAtTheFirstWantedFrame() {
        assertEquals(4, stop(0, true, 10) { it != 4 && it != 7 })
        assertEquals(9_999, stop(0, true, 10_000) { it != 9_999 })
    }

    @Test fun atTheEndItReturnsTheBoundaryFrame() {
        assertEquals(9, stop(2, true, 10) { true })
        assertEquals(0, stop(5, false, 10) { true })
    }

    @Test fun nothingToMoveToIsNull() {
        assertNull(stop(9, true, 10) { true })
        assertNull(stop(0, false, 10) { true })
    }

    @Test fun scansBackwards() {
        assertEquals(2, stop(8, false, 10) { it != 2 })
    }

    @Test fun aScanTheUserLeftMovesNothing() {
        var calls = 0
        assertNull(stop(0, true, 10, wanted = { calls < 3 }) { calls++; true })
    }
}
