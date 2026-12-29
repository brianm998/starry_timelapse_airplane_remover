package com.star.desktop.ui.app

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** The order of closes, opens and the quit, with the engine's answer to `Session.Close` held back. */
class SessionLifecycleTest {
    private val answer = CompletableDeferred<Unit>()
    private val events = ArrayList<String>()

    private fun test(body: suspend (SessionLifecycle) -> Unit) = runBlocking {
        val scope = CoroutineScope(coroutineContext + Job())
        try {
            val lifecycle = SessionLifecycle(scope) { events += "close"; answer.await(); events += "closed" }
            withTimeout(10_000) { body(lifecycle) }
        } finally {
            scope.cancel()
        }
    }

    private suspend fun settle() = repeat(20) { yield() }

    @Test fun theStartScreenShowsBeforeTheCloseIsAnswered() = test { lifecycle ->
        val job = lifecycle.unload { events += "start screen" }
        assertEquals(listOf("start screen"), events)
        settle()
        assertEquals(listOf("start screen", "close"), events)
        assertTrue(lifecycle.isClosing)
        answer.complete(Unit)
        job.join()
        assertFalse(lifecycle.isClosing)
    }

    @Test fun aSecondCloseWhileWaitingIsTheSameOne() = test { lifecycle ->
        val first = lifecycle.close()
        settle()
        assertTrue(first === lifecycle.close())
        answer.complete(Unit)
        first.join()
        assertEquals(listOf("close", "closed"), events)
    }

    @Test fun anOpenDuringACloseStartsAfterIt() = test { lifecycle ->
        val opened = CompletableDeferred<Unit>()
        lifecycle.close()
        lifecycle.open(onWaiting = { events += "waiting" }) { events += "open"; opened.complete(Unit) }
        settle()
        assertEquals(listOf("close", "waiting"), events)
        answer.complete(Unit)
        opened.await()
        assertEquals(listOf("close", "waiting", "closed", "open"), events)
    }

    /** An open given up while it waited must not let the next one past the close. */
    @Test fun aSecondOpenDuringACloseStillWaits() = test { lifecycle ->
        val opened = CompletableDeferred<Unit>()
        lifecycle.close()
        lifecycle.open(onWaiting = {}) { events += "first open" }
        settle()
        lifecycle.open(onWaiting = {}) { events += "second open"; opened.complete(Unit) }
        settle()
        assertEquals(listOf("close"), events)
        answer.complete(Unit)
        opened.await()
        assertEquals(listOf("close", "closed", "second open"), events)
    }

    @Test fun quittingIsSetBeforeTheExitAndWaitsForTheClose() = test { lifecycle ->
        val exited = CompletableDeferred<Boolean>()
        var exits = 0
        val quit = {
            lifecycle.quit(10_000, 10_000, shutdown = { events += "shutdown" }, exit = { exits++; exited.complete(lifecycle.quitting.value) })
        }
        lifecycle.close()
        quit()
        assertTrue(lifecycle.quitting.value, "quitting is said at once")
        quit()
        settle()
        assertEquals(listOf("close"), events, "the quit did not wait for the close")
        answer.complete(Unit)
        assertTrue(exited.await(), "quitting was not set when the exit ran")
        settle()
        assertEquals(listOf("close", "closed", "shutdown"), events)
        assertEquals(1, exits)
        lifecycle.open(onWaiting = {}) { events += "open" }
        settle()
        assertFalse("open" in events, "something was opened while quitting")
    }
}
