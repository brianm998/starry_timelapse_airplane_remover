package com.star.desktop.engine

import com.star.desktop.i18n.localized
import com.star.desktop.util.Log
import com.star.desktop.util.LogBuffer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.io.Writer

/** How the engine ended, in the few words the badge has room for (see [EngineStatus.Failed]). */
enum class EngineFailure { OUT_OF_MEMORY, CRASHED, EXITED, STOPPED, NOT_RESPONDING }

/** Why the daemon is gone: the sentence for the overlay, and the kind of end it was. */
data class EngineDeath(val description: String, val failure: EngineFailure)

/**
 * Spawns and supervises the `stard` child process (design §4).
 *
 * Owns its three streams: **stdin** (client→daemon frames), **stdout** (daemon→client frames),
 * **stderr** (human-readable daemon logs → drained to a sink; never parsed as protocol).
 *
 * Fixes vs the v1 client:
 *  - **No `--log-file`** — that flag does not exist on `stard` and makes it exit non-zero. The real
 *    CLI is `stard --scratch <dir> [-l|--log-level debug|info|warn|error]`. A log file is achieved by
 *    routing the drained stderr to a sink.
 */
class DaemonProcess(
    private val binaryPath: String,
    private val scratchDir: String,
    private val logLevel: String = "info",
    /** Opens [logFile] for writing; a parameter so a test can hand in one that fails, as on a full disk. */
    private val openLogWriter: (File) -> Writer = { it.bufferedWriter() },
    private val onStderrLine: (String) -> Unit = { System.err.println("[stard] $it"); LogBuffer.addEngineLine(it) },
) {
    private var process: Process? = null
    private var stderrJob: Job? = null
    private var shutdownHook: Thread? = null

    /**
     * Where this daemon's stderr is also written. In a packaged app [onStderrLine]'s default,
     * System.err, goes nowhere a user can reach, and the daemon's own diagnostic log never sees
     * the one line that matters most — a Swift `fatalError` prints to stderr and nothing else —
     * so without this a Windows engine that died on startup left no trace at all.
     */
    val logFile: File = File(File(scratchDir, "logs"), "stard.log")

    /** The last few stderr lines, kept so a death can be explained rather than just reported. */
    private val recentStderr = ArrayDeque<String>()
    private val stderrLock = Any()

    val stdin: OutputStream get() = process?.outputStream ?: error("daemon not started")
    val stdout: InputStream get() = process?.inputStream ?: error("daemon not started")

    fun start(logScope: CoroutineScope) {
        File(scratchDir).mkdirs()
        val log = EngineLog(openLog())
        val proc = ProcessBuilder(binaryPath, "--scratch", scratchDir, "--log-level", logLevel)
            .redirectErrorStream(false) // keep stdout (frames) and stderr (logs) separate
            .start()
        process = proc
        log.line("# stard started: $binaryPath (pid ${proc.pid()})")
        // Insurance against an orphaned daemon if the JVM exits abnormally (stdin-EOF is the normal path).
        // Kept so destroy() can remove it: otherwise every restart leaves one more hook holding a dead Process.
        removeShutdownHook() // a start without a destroy in between must not stack a second hook
        val hook = Thread { if (proc.isAlive) end(proc, KILL_GRACE_MS) }
        Runtime.getRuntime().addShutdownHook(hook)
        shutdownHook = hook
        stderrJob = logScope.launch(Dispatchers.IO) {
            try {
                try {
                    proc.errorStream.bufferedReader().forEachLine { line ->
                        synchronized(stderrLock) {
                            recentStderr.addLast(line)
                            while (recentStderr.size > STDERR_TAIL) recentStderr.removeFirst()
                        }
                        log.line(line)
                        onStderrLine(line)
                    }
                } catch (e: IOException) {
                    // destroy() and stop() cancel this job and then close the stream under the read; any other failure is worth a word
                    if (isActive) Log.w("Daemon") { "the engine's stderr can no longer be read: ${e.message}" }
                }
                // stderr closes when the process exits; record how, so the log stands on its own.
                // Bounded: after destroy() the stream is closed even if the process ignores the request to leave.
                val _ = runCatching { proc.waitFor(KILL_GRACE_MS + FORCE_WAIT_MS, java.util.concurrent.TimeUnit.MILLISECONDS) }
                // the status, not the sentence: the log is read by whoever gets the bug report, in whatever language the user reads
                // from `proc`, not `process`, which destroy() has already cleared
                val status = runCatching { proc.exitValue() }.getOrNull()
                log.line("# stard exited: ${status?.let { "status $it" } ?: "still running"}")
            } finally {
                log.close()
            }
        }
    }

    /** Open [logFile] for this run, keeping the previous run's as `stard.1.log` — a restart must not erase the crash it is recovering from. */
    private fun openLog(): Writer? = runCatching {
        logFile.parentFile.mkdirs()
        if (logFile.exists()) {
            val previous = File(logFile.parentFile, "stard.1.log")
            previous.delete()
            logFile.renameTo(previous)
        }
        openLogWriter(logFile)
    }.getOrNull()

    /**
     * The engine log as the stderr drain writes it. A write that fails (a full disk) ends the logging, never the drain: a stderr nobody
     * reads closes the engine's pipe, and its next log line can take the whole run down with it.
     */
    private class EngineLog(private var writer: Writer?) {
        fun line(text: String) {
            val w = writer ?: return
            try {
                w.appendLine(text)
                w.flush()
            } catch (e: IOException) {
                close()
                Log.w("Daemon") { "the engine log can no longer be written, so it stops here: ${e.message}" }
            }
        }

        fun close() {
            val w = writer ?: return
            writer = null
            val _ = runCatching { w.close() } // close flushes, and so fails again on a full disk
        }
    }

    fun isAlive(): Boolean = process?.isAlive == true

    fun exitValueOrNull(): Int? = try {
        process?.exitValue()
    } catch (_: IllegalThreadStateException) {
        null // still running
    }

    /** The last stderr lines the daemon produced, oldest first. */
    fun stderrTail(): List<String> = synchronized(stderrLock) { recentStderr.toList() }

    /**
     * Why the daemon is gone, in a sentence, or null if it is still running.
     *
     * The exit status is the useful part and was being thrown away: `exitValueOrNull()` existed
     * but nothing ever called it, so a daemon killed by the OS and a daemon that quit normally
     * were reported to the user identically, as "engine stopped". On Unix a process killed by
     * signal N exits with 128+N, so 137 is SIGKILL — which for stard almost always means the
     * system ran out of memory, exactly the failure the whole crash-reporting effort is about.
     */
    fun deathDescription(): String? = death()?.description

    /** [deathDescription] with the kind of end it was, which the engine badge shows in a few words. Null if the daemon is still running. */
    fun death(): EngineDeath? {
        val code = exitValueOrNull() ?: return null

        fun crashed(how: String) = localized("ui.engine_death.crashed", how) to EngineFailure.CRASHED
        val (cause, failure) = when (code) {
            0 -> localized("ui.engine_death.exited_normally") to EngineFailure.EXITED
            // Windows NTSTATUS values (Java reports them as signed ints). These fire before stard can
            // log anything, so without naming them the user only sees "engine stopped".
            0xC0000135.toInt() -> localized("ui.engine_death.dll_missing", "0xC0000135") to EngineFailure.STOPPED
            0xC0000139.toInt() -> localized("ui.engine_death.dll_wrong_version", "0xC0000139") to EngineFailure.STOPPED
            0xC000007B.toInt() -> localized("ui.engine_death.dll_wrong_architecture", "0xC000007B") to EngineFailure.STOPPED
            0xC0000005.toInt() -> crashed("access violation, 0xC0000005")
            // A Swift fatalError / precondition failure traps; on Windows that surfaces as one of
            // these rather than a signal.
            0xC000001D.toInt() -> crashed("illegal instruction, 0xC000001D")
            0x80000003.toInt() -> crashed("breakpoint trap, 0x80000003")
            0xC0000409.toInt() -> crashed("fail-fast, 0xC0000409")
            0xC00000FD.toInt() -> crashed("stack overflow, 0xC00000FD")
            137 -> localized("ui.engine_death.killed_out_of_memory") to EngineFailure.OUT_OF_MEMORY
            143 -> localized("ui.engine_death.asked_to_stop") to EngineFailure.STOPPED
            139 -> crashed("SIGSEGV")
            134 -> crashed("SIGABRT")
            138 -> crashed("SIGBUS")
            133 -> crashed("SIGTRAP")
            132 -> crashed("SIGILL") // a Swift fatalError / precondition failure
            in 129..192 -> localized("ui.engine_death.killed_by_signal", code - 128) to EngineFailure.STOPPED
            else -> localized("ui.engine_death.exited_with_status", code) to EngineFailure.STOPPED
        }

        // The daemon's own last words, when it managed any. Its crash handler writes a
        // "*** star has crashed ***" block to stderr, and StarWarnings writes memory-pressure
        // warnings there too, so the tail usually says more than the exit code alone.
        // "Fatal error:" is Swift's own fatalError/precondition text — the only explanation a
        // trap leaves, and it says exactly what went wrong ("could not load resource bundle…").
        val tail = stderrTail().filter { it.isNotBlank() }
        val detail = tail.lastOrNull { it.contains("Fatal error") }
            ?: tail.lastOrNull { it.contains("STAR-WARNING") || it.contains("ERROR") || it.contains("crashed") }

        val where = if (logFile.exists()) " (${localized("ui.engine_death.engine_log", logFile.absolutePath)})" else ""
        return EngineDeath((if (detail != null) "$cause — $detail" else cause) + where, failure)
    }

    fun destroy() {
        stderrJob?.cancel()
        val _ = runCatching { process?.outputStream?.close() } // close stdin → daemon gets EOF (clean-exit backstop, design §2.1)
        process?.destroy()
        process = null
        removeShutdownHook()
    }

    /**
     * Stop the daemon and do not return until it is gone: close stdin, ask it to terminate, and after [graceMs] kill it outright. A stard that is
     * SIGSTOPped or stuck ignores both EOF and SIGTERM. On Windows the asking is left out (see [end]). Blocking: call on `Dispatchers.IO`. [isAlive] reflects the real state afterwards.
     */
    fun stop(graceMs: Long) {
        stderrJob?.cancel()
        val proc = process ?: return
        end(proc, graceMs)
        removeShutdownHook()
    }

    private fun end(proc: Process, graceMs: Long) {
        val _ = runCatching { proc.outputStream.close() }
        // On Windows destroy() is already a hard kill: give the daemon the grace to leave on the EOF first.
        if (!isWindows()) proc.destroy()
        val gone = runCatching { proc.waitFor(graceMs, java.util.concurrent.TimeUnit.MILLISECONDS) }.getOrDefault(false)
        if (!gone) {
            proc.destroyForcibly()
            val _ = runCatching { proc.waitFor(FORCE_WAIT_MS, java.util.concurrent.TimeUnit.MILLISECONDS) }
        }
    }

    /** Take back the hook [start] added. Throws IllegalStateException while the JVM is already shutting down, where the hook is about to run anyway. */
    private fun removeShutdownHook() {
        val hook = shutdownHook ?: return
        shutdownHook = null
        val _ = runCatching { Runtime.getRuntime().removeShutdownHook(hook) }
    }

    companion object {
        /** How many stderr lines to keep for [deathDescription]. */
        private const val STDERR_TAIL = 50

        /** The daemon's own limit on an orderly stop after SIGTERM (`StarShutdown.gracePeriod`). */
        internal const val DAEMON_GRACE_MS = 5_000L

        /** How long the daemon gets to leave before it is killed: longer than its own limit, so it is never cut off inside it. */
        internal const val KILL_GRACE_MS = DAEMON_GRACE_MS + 3_000L
        internal const val FORCE_WAIT_MS = 2_000L

        /**
         * Resolve the `stard` binary. Precedence:
         *  1. `-Dstar.stard.path=...` system property (dev override),
         *  2. `STARD_PATH` env var,
         *  3. the packaged distribution's bundled resources (`compose.application.resources.dir`,
         *     where `stageAppResources` placed stard alongside ffmpeg/ffprobe),
         *  4. next to the app executable (distribution bundle),
         *  5. developer build trees, RELEASE preferred over debug (daemon/.build/{release,debug}/stard
         *     relative to common roots). Debug stard runs the StarCore pipeline ~5-10x slower and is never
         *     debugged under this client, so a debug fallback is allowed but warned about loudly.
         */
        fun resolveStardBinary(): String {
            System.getProperty("star.stard.path")?.let { if (File(it).canExecute()) return it }
            System.getenv("STARD_PATH")?.let { if (File(it).canExecute()) return it }

            val execDir = runCatching {
                File(DaemonProcess::class.java.protectionDomain.codeSource.location.toURI()).parentFile
            }.getOrNull()

            val exeName = if (isWindows()) "stard.exe" else "stard"
            val candidates = buildList {
                // Packaged app: Compose stages the native binaries (stard + ffmpeg/ffprobe) here.
                System.getProperty("compose.application.resources.dir")?.let { add(File(it, exeName)) }
                if (execDir != null) {
                    add(File(execDir, exeName))
                    add(File(execDir.parentFile ?: execDir, exeName))
                }
                // Developer trees — relative to the working dir or a parent containing `daemon/`.
                val roots = listOf(".", "..", "../..")
                for (r in roots) {
                    add(File(r, "daemon/.build/release/$exeName"))
                    add(File(r, "daemon/.build/debug/$exeName"))
                }
            }
            val resolved = candidates.firstOrNull { it.exists() && it.canExecute() }?.absolutePath
                ?: error(
                    "stard binary not found. Set -Dstar.stard.path=/path/to/stard, or build the daemon " +
                        "(cd daemon && swift build -c release) so daemon/.build/release/stard exists.",
                )
            if (resolved.replace(File.separatorChar, '/').contains("/.build/debug/")) {
                Log.w("Daemon") {
                    "using a DEBUG stard at $resolved — the StarCore pipeline runs ~5-10x slower here. " +
                        "Build release instead: (cd daemon && swift build -c release)"
                }
            }
            return resolved
        }

        fun defaultScratchDir(): String =
            File(System.getProperty("user.home"), ".star-scratch").absolutePath

        private fun isWindows(): Boolean =
            System.getProperty("os.name").orEmpty().lowercase().contains("win")
    }
}
