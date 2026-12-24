package com.star.desktop.ui.sequence

import com.star.desktop.i18n.localized
import com.star.desktop.util.Log
import kotlinx.coroutines.CancellationException

/**
 * Tells the user that something a frame shows could not be loaded. One is shared by a sequence's frames, so that an engine that is down
 * is reported once rather than for every frame looked at; the next load that works ([succeeded]) makes the failure news again.
 */
class LoadFailures(private val onError: (String) -> Unit) {
    private val reported = mutableSetOf<String>()

    fun failed(frameIndex: Int, e: Throwable) {
        if (e is CancellationException) return
        val cause = e.message ?: e.toString()
        Log.w("Load") { "frame $frameIndex: $cause" }
        if (synchronized(reported) { reported.add(cause) }) onError(localized("ui.error_processing_frame", frameIndex, cause))
    }

    fun succeeded() = synchronized(reported) { reported.clear() }

    /** [block]'s answer, or null after reporting that it failed. */
    suspend fun <T> orNull(frameIndex: Int, block: suspend () -> T): T? =
        try {
            block().also { succeeded() }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            failed(frameIndex, e)
            null
        }
}
