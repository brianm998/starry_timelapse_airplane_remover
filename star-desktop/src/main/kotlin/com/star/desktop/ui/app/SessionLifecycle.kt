package com.star.desktop.ui.app

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The order opens, closes and the quit happen in. The engine may take minutes over a close (it stops the run and writes out what is pending), so
 * the screen never waits for one: an open asked for meanwhile waits behind it instead, and so does a quit.
 */
internal class SessionLifecycle(private val scope: CoroutineScope, private val closeSession: suspend () -> Unit) {
    private var opening: Job? = null
    private var closing: Job? = null

    private val _quitting = MutableStateFlow(false)
    val quitting: StateFlow<Boolean> = _quitting.asStateFlow()

    /** Whether the engine has a close still to answer. */
    val isClosing: Boolean @Synchronized get() = closing?.isActive == true

    /**
     * Close the open session, returning the job that does. While one is in progress it is that one: nothing can have been opened since, so there
     * is nothing more to close. The job is not the caller's, so giving up on waiting for it does not give up the close.
     */
    @Synchronized
    fun close(): Job = closing?.takeIf { it.isActive } ?: scope.launch { closeSession() }.also { closing = it }

    /** Leave the session: [showStart] tears it down and puts the start screen up now, and the engine is told behind it. */
    fun unload(showStart: () -> Unit): Job {
        showStart()
        return close()
    }

    /**
     * Run [block], which opens a source. An open already going is given up, and has finished unwinding before this one starts; a close in progress
     * is waited for too, [onWaiting] being called first so the screen can say so. Refused once quitting.
     */
    @Synchronized
    fun open(onWaiting: () -> Unit, block: suspend CoroutineScope.() -> Unit) {
        if (_quitting.value) return
        val previous = opening
        previous?.cancel()
        val close = closing
        opening = scope.launch {
            previous?.join()
            if (close?.isActive == true) {
                onWaiting()
                close.join()
            }
            block()
        }
    }

    /** Give up the open in flight. A close it was waiting on goes on. */
    @Synchronized
    fun cancelOpen() { opening?.cancel() }

    /**
     * Quit, once: [quitting] is set, an open is given up, a close in progress is waited for (at most [closeWaitMs]), the engine is shut down
     * (at most [shutdownWaitMs]) and then [exit] is called.
     */
    fun quit(closeWaitMs: Long, shutdownWaitMs: Long, shutdown: suspend () -> Unit, exit: () -> Unit) {
        val close = synchronized(this) {
            if (!_quitting.compareAndSet(expect = false, update = true)) return
            opening?.cancel()
            closing
        }
        scope.launch {
            withTimeoutOrNull(closeWaitMs) { close?.join() }
            withTimeoutOrNull(shutdownWaitMs) { runCatching { shutdown() } }
            exit()
        }
    }
}
