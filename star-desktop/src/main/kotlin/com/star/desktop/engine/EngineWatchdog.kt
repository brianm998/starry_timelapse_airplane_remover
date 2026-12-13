package com.star.desktop.engine

import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Heartbeat for a live engine: every [intervalMs] it calls [ping] (a cheap round trip, `Daemon.Hello`). A ping that does not come back within
 * [timeoutMs] means the engine is alive but not answering, and [onUnresponsive] is called once. A ping that fails (the connection closed) ends
 * the loop quietly: the death monitor owns that case.
 */
class EngineWatchdog(
    private val ping: suspend () -> Unit,
    private val intervalMs: Long,
    private val timeoutMs: Long,
    private val onUnresponsive: suspend () -> Unit,
) {
    suspend fun run() {
        while (true) {
            delay(intervalMs)
            val answered = try {
                withTimeoutOrNull(timeoutMs) { ping(); true } ?: false
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                return
            }
            if (!answered) {
                onUnresponsive()
                return
            }
        }
    }
}
