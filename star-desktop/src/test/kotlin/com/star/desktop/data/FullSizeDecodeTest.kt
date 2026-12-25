package com.star.desktop.data

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** A full-size decode cannot be interrupted and holds hundreds of MB: they must not run side by side. */
class FullSizeDecodeTest {
    @Test fun aBlockingReaderNeverSeesTwoFullSizeDecodesAtOnce() = runBlocking {
        val entered = CountDownLatch(1)
        val release = Semaphore(0)
        val running = AtomicInteger()
        val most = AtomicInteger()
        val read = CopyOnWriteArrayList<String>()
        val cache = ImageCache(ImageCache.DEFAULT_MAX_BYTES) { path, _ ->
            most.accumulateAndGet(running.incrementAndGet()) { a, b -> maxOf(a, b) }
            read += path
            entered.countDown()
            release.tryAcquire(5, TimeUnit.SECONDS)
            running.decrementAndGet()
            null
        }
        val first = launch(Dispatchers.Default) { cache.loadUncached("first") }
        assertTrue(entered.await(3, TimeUnit.SECONDS))
        // Stepping on while it decodes: the one stepped past is cancelled while it waits, the last is wanted.
        val skipped = async(Dispatchers.Default) { cache.loadUncached("skipped") }
        delay(100)
        first.cancel()
        skipped.cancel()
        val wanted = launch(Dispatchers.Default) { cache.loadUncached("wanted") }
        delay(200)
        assertEquals(listOf("first"), read.toList(), "a second decode started beside a cancelled one that is still running")

        release.release(3)
        joinAll(first, skipped, wanted)
        assertEquals(1, most.get())
        assertEquals(listOf("first", "wanted"), read.toList())
    }
}
