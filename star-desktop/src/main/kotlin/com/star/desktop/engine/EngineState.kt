package com.star.desktop.engine

import com.star.desktop.i18n.Strings
import com.star.desktop.i18n.localized
import com.star.desktop.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import com.star.proto.Warning
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.plus
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/** Connection lifecycle status surfaced to the UI. */
sealed interface EngineStatus {
    data object Disconnected : EngineStatus
    data object Connecting : EngineStatus
    data class Connected(val daemonVersion: String, val scratchDir: String) : EngineStatus
    /** The engine is gone: [message] is the whole reason (for the overlay and a bug report), [failure] the kind of end it was (for the badge). */
    data class Failed(val message: String, val failure: EngineFailure = EngineFailure.STOPPED) : EngineStatus
}

/**
 * Owns the `stard` child process, the [StdioConnection], and the typed [StarClient]; performs the
 * `Daemon.Hello` handshake and surfaces connection status.
 *
 * Fixes vs the v1 client: status is held as a [StateFlow] (callers never block in a `collect` to
 * learn the engine came up), and connection death is monitored in its own coroutine. Re-opening the
 * previously-open session after a crash is the caller's job (it holds the session config path);
 * [restart] brings the engine back up and reports `Connected`, then the app re-opens.
 *
 * [start], [shutdown] and [restart] may be called from any thread: one mutex orders them, and whatever else ends an engine (its death,
 * the watchdog) takes it too. [EngineStatus.Failed] is published only for an end nobody here asked for.
 */
class EngineState(
    private val scope: CoroutineScope,
    private val clientVersion: String = "2.0.0",
    private val scratchDir: String = DaemonProcess.defaultScratchDir(),
    /**
     * Finds the daemon; throws when there is none to run. Called by [start], not while this is built: the app builds it before its
     * window, so a throw there would end the process with nothing shown.
     */
    private val resolveBinary: () -> String = DaemonProcess::resolveStardBinary,
    /** How long the first Hello may take (first launch can be slow: Gatekeeper, classifier registration). */
    private val helloTimeoutMs: Long = 60_000,
    private val pingIntervalMs: Long = 10_000,
    /** Generous on purpose: a heavy run saturates the machine, and a false "not responding" mid-run is worse than a late one. */
    private val pingTimeoutMs: Long = 45_000,
    private val killGraceMs: Long = DaemonProcess.KILL_GRACE_MS,
) {
    internal companion object {
        /** How long the Shutdown request is given before the engine is stopped without its answer. */
        const val SHUTDOWN_ANSWER_MS = 2_000L
    }

    private class HelloTimeout : Exception("the engine did not answer Hello")

    /** One engine: its process, its connection and the coroutines that live as long as they do. */
    private class Link(val process: DaemonProcess, val connection: StdioConnection, val warningsForwarder: Job) {
        /** Set before this engine is stopped on purpose, so that the death monitor says nothing about its end. */
        val stopping = AtomicBoolean(false)
        var watchdog: Job? = null
    }

    /** Held while an engine is brought up or taken down. */
    private val lifecycle = Mutex()

    /** How many starts have run to an outcome: a caller that waited while one did takes that outcome instead of spawning again. */
    @Volatile
    private var finishedStarts = 0

    /** How many shutdowns and restarts have been asked for, so that a start can tell that one arrived before it had anything to close. */
    private val stopRequests = AtomicInteger()

    /** The engine's own log: what it wrote to stderr, which this client keeps beside its scratch directory (see [DaemonProcess.logFile]). */
    val engineLogPath: String get() = java.io.File(java.io.File(scratchDir, "logs"), "stard.log").absolutePath

    private val _status = MutableStateFlow<EngineStatus>(EngineStatus.Disconnected)
    val status: StateFlow<EngineStatus> = _status.asStateFlow()

    /**
     * Warnings the daemon pushed — memory pressure, output it could not write, a disk with no
     * room for the run.
     *
     * Owned here rather than exposed straight off [StdioConnection] because the connection is
     * replaced on every restart, and a collector bound to one instance would go quiet the
     * first time the engine came back. Callers subscribe once and keep receiving.
     */
    private val _warnings = MutableSharedFlow<Warning>(
        // The last few are kept for a collector that is not subscribed yet: the daemon's report of a run that was killed arrives right after Hello,
        // which can be before the app has started listening, and a report nobody hears is a crash nobody is told about.
        replay = 4,
        extraBufferCapacity = 16,
        onBufferOverflow = BufferOverflow.DROP_OLDEST,
    )
    val warnings: SharedFlow<Warning> = _warnings.asSharedFlow()

    /** The engine that is up or coming up. Written only with [lifecycle] held; [abortStart] reads it without. */
    @Volatile
    private var current: Link? = null

    /** The typed client, valid only while [status] is [EngineStatus.Connected]. */
    @Volatile
    var client: StarClient? = null
        private set

    /** A test's stand-in for [start]: [client] is taken as connected, and no daemon is spawned. */
    internal fun attachForTest(client: StarClient) {
        this.client = client
        _status.value = EngineStatus.Connected("test", "")
    }

    /**
     * Spawn the daemon, connect, and complete a Hello handshake. Returns once the engine is up or has failed to come up; false on failure.
     * Calls made while one is under way wait for it and share its outcome.
     */
    suspend fun start(): Boolean {
        val seen = finishedStarts
        return lifecycle.withLock {
            if (finishedStarts != seen) _status.value is EngineStatus.Connected else startLocked()
        }
    }

    /** Not cancellable once begun: a caller that gives up must not leave a half-started engine behind. [shutdown] is what cuts it short. */
    private suspend fun startLocked(): Boolean = withContext(NonCancellable) {
        if (_status.value is EngineStatus.Connected) return@withContext true
        _status.value = EngineStatus.Connecting
        try {
            launchEngine()
        } finally {
            finishedStarts++
        }
    }

    private suspend fun launchEngine(): Boolean {
        val binaryPath = try {
            resolveBinary()
        } catch (e: Exception) {
            // The reason is a developer's (where to build the daemon, how to point at one): the log has it, the user is told what to do.
            Log.w("Engine") { e.message ?: e.toString() }
            _status.value = EngineStatus.Failed(localized("ui.engine_death.not_found"))
            return false
        }
        var started: DaemonProcess? = null
        var link: Link? = null
        val asked = stopRequests.get()
        return try {
            val proc = DaemonProcess(binaryPath, scratchDir)
            started = proc
            proc.start(scope)
            // input = daemon stdout (we read), output = daemon stdin (we write).
            // Dedicated connection scope so its IO coroutines aren't tied to a UI scope's lifecycle.
            val conn = StdioConnection(proc.stdout, proc.stdin, scope + SupervisorJob())
            conn.start()
            val cli = StarClient(conn)

            // Forward this connection's warnings onto the long-lived flow above. Before Hello, not after: the daemon's report of a run that was
            // killed is sent as soon as it has answered, and one that arrived before anybody was listening would be a crash nobody is told about.
            val forwarder = scope.launch(start = CoroutineStart.UNDISPATCHED) { conn.warnings.collect { _warnings.tryEmit(it) } }
            val up = Link(proc, conn, forwarder)
            link = up
            current = up
            if (stopRequests.get() != asked) abort(up) // asked for while the process was being spawned

            val hello = withTimeoutOrNull(helloTimeoutMs) { cli.hello(clientVersion, Strings.currentCode) } ?: throw HelloTimeout()

            client = cli
            _status.value = EngineStatus.Connected(hello.daemonVersion, hello.scratchDir)
            monitorDeath(up)
            up.watchdog = watch(up, cli)
            true
        } catch (e: Throwable) {
            // [shutdown] closed the connection under the Hello: not a failure.
            if (link?.stopping?.get() == true) {
                stopLink(link)
                _status.value = EngineStatus.Disconnected
                return false
            }
            // A daemon that dies before answering Hello fails the call with "connection closed";
            // what the process says about its own death is the part worth showing. This is the
            // path every startup crash takes — the Windows engine that could not find its
            // resources was reported as nothing more than "connection closed".
            val failed = if (e is HelloTimeout) {
                EngineStatus.Failed(localized("ui.engine_death.not_responding"), EngineFailure.NOT_RESPONDING)
            } else {
                val death = started?.let { awaitDeath(it) }
                EngineStatus.Failed(death?.description ?: e.message ?: localized("ui.engine_death.failed_to_start"), death?.failure ?: EngineFailure.STOPPED)
            }
            if (link != null) stopLink(link) else started?.destroy()
            _status.value = failed
            false
        }
    }

    /** Monitor death in its own coroutine (does not block [start]). */
    private fun monitorDeath(link: Link) {
        scope.launch {
            val cause = link.connection.closed.await()
            if (link.stopping.get()) return@launch // stopped on purpose, by whoever says so
            lifecycle.withLock {
                if (link.stopping.get() || current !== link) return@withLock
                client = null
                val death = awaitDeath(link.process)
                _status.value = EngineStatus.Failed(
                    death?.description ?: cause?.message ?: localized("ui.engine_death.stopped_unexpectedly"),
                    death?.failure ?: EngineFailure.STOPPED,
                )
                link.watchdog?.cancel()
                stopLink(link)
            }
        }
    }

    private fun watch(link: Link, cli: StarClient): Job = scope.launch {
        val dog = EngineWatchdog(
            ping = { cli.hello(clientVersion, Strings.currentCode) },
            intervalMs = pingIntervalMs,
            timeoutMs = pingTimeoutMs,
        ) {
            lifecycle.withLock {
                if (link.stopping.get() || current !== link) return@withLock
                link.stopping.set(true) // the reason is said here; the exit 137 of the kill would read as out of memory
                client = null
                _status.value = EngineStatus.Failed(localized("ui.engine_death.not_responding"), EngineFailure.NOT_RESPONDING)
                stopLink(link)
            }
        }
        dog.run()
    }

    /**
     * Prefer what the process itself says over what the broken pipe says. A connection that
     * closes because the daemon was killed reports something generic like "connection closed";
     * the exit status says *why*, and 137 in particular means the system killed it for memory.
     * Gives the process a moment to be reaped — the pipe closes fractionally before the exit
     * status lands. Null if it is (still) alive.
     */
    private suspend fun awaitDeath(proc: DaemonProcess): EngineDeath? {
        var death = proc.death()
        if (death == null) {
            withTimeoutOrNull(2_000) {
                while (death == null) {
                    delay(50)
                    death = proc.death()
                }
            }
        }
        return death
    }

    /**
     * Tell the engine the language now in use, so that what it writes (its warnings and errors) follows a change made while it is running. It is
     * the Hello of the start again, which the daemon takes as often as it is sent; a language that could not be sent is the engine's to keep.
     */
    suspend fun announceLanguage() {
        try {
            client?.hello(clientVersion, Strings.currentCode)
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w("Engine") { "could not tell the engine the language: ${e.message}" }
        }
    }

    /** Tear down and bring the engine back up (the app re-opens its session afterward). */
    suspend fun restart(): Boolean {
        abortStart()
        return lifecycle.withLock {
            shutdownLocked()
            startLocked()
        }
    }

    /** Graceful shutdown: ask the daemon to exit, then close the pipe (EOF backstop) and the process. */
    suspend fun shutdown() {
        abortStart()
        lifecycle.withLock { shutdownLocked() }
    }

    /** A start still waiting on Hello holds [lifecycle] for up to [helloTimeoutMs]: closing its connection ends the wait. */
    private fun abortStart() {
        stopRequests.incrementAndGet()
        val link = current ?: return
        if (_status.value !is EngineStatus.Connecting) return
        abort(link)
    }

    private fun abort(link: Link) {
        link.stopping.set(true)
        link.connection.close()
    }

    private suspend fun shutdownLocked() {
        val link = current
        link?.stopping?.set(true) // before asking: the engine's exit closes the connection
        link?.watchdog?.cancel()
        // the engine records the stop as deliberate before it drains; a hung engine must not hold this up
        val _ = runCatching { withTimeoutOrNull(SHUTDOWN_ANSWER_MS) { client?.shutdown() } }
        if (link != null) stopLink(link)
        client = null
        _status.value = EngineStatus.Disconnected
    }

    /** Close the connection and stop the process, killing it after the grace period. With [lifecycle] held. */
    private suspend fun stopLink(link: Link) {
        if (current === link) current = null
        client = null
        link.warningsForwarder.cancel()
        withContext(NonCancellable + Dispatchers.IO) {
            link.connection.close()
            link.process.stop(killGraceMs)
        }
    }
}
