package com.star.desktop.util

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineName

/** Logs an exception nothing caught in a coroutine and passes it to [onError], so it is neither lost nor ends the app silently. */
fun coroutineErrorHandler(onError: (Throwable) -> Unit): CoroutineExceptionHandler =
    CoroutineExceptionHandler { ctx, e ->
        if (e is CancellationException) return@CoroutineExceptionHandler
        Log.e("Coroutine", e) { "uncaught in ${ctx[CoroutineName]}" }
        val _ = runCatching { onError(e) }
    }
