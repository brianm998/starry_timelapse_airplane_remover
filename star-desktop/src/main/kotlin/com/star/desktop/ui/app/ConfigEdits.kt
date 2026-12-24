package com.star.desktop.ui.app

import com.star.proto.Config
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async

/**
 * The one place a single setting is changed in the session config: each edit reads the config, changes it and writes it, one at a
 * time in the order asked for, so that quick changes cannot put each other's values back.
 *
 * An edit's result is null when it was stored, else why it was not (already [report]ed): whoever would go on to process with the
 * setting looks at that first, so that a run never starts with the old value.
 */
internal class ConfigEdits(
    private val scope: CoroutineScope,
    private val read: suspend () -> Config,
    private val write: suspend (Config) -> Unit,
    private val report: (String) -> Unit,
) {
    private var last: Deferred<String?>? = null

    /** The latest edit asked for, or null when there has been none: awaiting it waits for all of them. */
    val latest: Deferred<String?>? get() = last

    /** [change] returns the config to write, or null when there is nothing to change. */
    fun edit(change: (Config) -> Config?): Deferred<String?> {
        val previous = last
        return scope.async {
            previous?.join()
            try {
                change(read())?.let { write(it) }
                null
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                val why = e.message ?: e.toString()
                report(why)
                why
            }
        }.also { last = it }
    }

    /**
     * [process], unless one of [writes] was not stored: then its reason is [report]ed again (the first report may have been dismissed
     * since) and nothing starts. True when [process] ran.
     */
    suspend fun startIfStored(vararg writes: Deferred<String?>?, process: () -> Unit): Boolean {
        for (stored in writes) {
            val why = stored?.await() ?: continue
            report(why)
            return false
        }
        process()
        return true
    }
}
