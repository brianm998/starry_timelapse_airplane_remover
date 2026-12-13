package com.star.desktop.util

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class CoroutineErrorsTest {
    @Test
    fun anUncaughtExceptionIsReportedAndSiblingsSurvive() = runBlocking {
        val seen = CopyOnWriteArrayList<Throwable>()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default + coroutineErrorHandler { seen += it })
        val ticks = AtomicInteger()
        val ticker = scope.launch { while (true) { ticks.incrementAndGet(); delay(5) } }
        val boom = IllegalStateException("boom")
        scope.launch { throw boom }.join()
        val before = ticks.get()
        delay(100)
        assertEquals(listOf<Throwable>(boom), seen.toList())
        assertTrue(ticker.isActive)
        assertTrue(ticks.get() > before)
        scope.cancel()
    }
}
