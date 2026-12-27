package com.star.desktop.engine

import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout

/**
 * `resolveStardBinary()` must find the daemon inside a packaged distribution — i.e. in the directory
 * named by Compose's `compose.application.resources.dir` property, where `stageAppResources` bundles
 * stard alongside ffmpeg/ffprobe. This is the production resolution path, so guard it.
 */
class DaemonProcessTest {

    private val isWindows = System.getProperty("os.name").orEmpty().lowercase().contains("win")
    private val exeName = if (isWindows) "stard.exe" else "stard"

    private var savedStardPath: String? = null
    private var savedResourcesDir: String? = null

    @BeforeTest fun saveProps() {
        savedStardPath = System.getProperty("star.stard.path")
        savedResourcesDir = System.getProperty("compose.application.resources.dir")
        // The -Dstar.stard.path dev override short-circuits resolution; clear it so we test the bundle path.
        System.clearProperty("star.stard.path")
    }

    @AfterTest fun restoreProps() {
        savedStardPath?.let { System.setProperty("star.stard.path", it) } ?: System.clearProperty("star.stard.path")
        savedResourcesDir?.let { System.setProperty("compose.application.resources.dir", it) } ?: System.clearProperty("compose.application.resources.dir")
    }

    @Test
    fun resolvesBundledStardFromComposeResourcesDir() {
        // STARD_PATH (env) would also short-circuit; if it's set in this environment, skip rather than mis-assert.
        if (System.getenv("STARD_PATH") != null) {
            println("[skip] resolvesBundledStardFromComposeResourcesDir — STARD_PATH is set in the environment")
            return
        }
        val resDir = Files.createTempDirectory("star-app-resources").toFile()
        val bundled = File(resDir, exeName)
        bundled.writeText("#!/bin/sh\nexit 0\n")
        assertTrue(bundled.setExecutable(true), "could not mark fake stard executable")

        System.setProperty("compose.application.resources.dir", resDir.absolutePath)

        assertEquals(
            bundled.absolutePath,
            DaemonProcess.resolveStardBinary(),
            "resolveStardBinary should return the stard bundled in the Compose resources dir",
        )
        resDir.deleteRecursively()
    }

    /**
     * A daemon that traps on startup — the Windows engine that could not find its resources — must
     * be reported with Swift's own "Fatal error" line, and that line must reach the engine log.
     * Before this the user saw "engine stopped" and nothing else, because the stderr tail filter
     * only looked for "ERROR"/"crashed" and stderr itself went to System.err.
     */
    @Test
    fun startupTrapIsExplainedAndLogged() {
        if (isWindows) {
            println("[skip] startupTrapIsExplainedAndLogged — needs a POSIX shell to fake the daemon")
            return
        }
        val dir = Files.createTempDirectory("star-trap").toFile()
        val fake = File(dir, "stard")
        fake.writeText(
            "#!/bin/sh\n" +
                "echo 'StarCore/resource_bundle_accessor.swift:12: Fatal error: could not load resource bundle' >&2\n" +
                "exit 132\n",
        )
        assertTrue(fake.setExecutable(true), "could not mark fake stard executable")

        val proc = DaemonProcess(fake.absolutePath, File(dir, "scratch").absolutePath, onStderrLine = {})
        kotlinx.coroutines.runBlocking {
            proc.start(this)
            kotlinx.coroutines.withTimeout(10_000) {
                while (proc.deathDescription() == null || !proc.logFile.readText().contains("# stard exited")) {
                    kotlinx.coroutines.delay(20)
                }
            }
        }
        val death = proc.deathDescription()!!
        assertTrue("SIGILL" in death, "exit 132 not named: $death")
        assertTrue("could not load resource bundle" in death, "Fatal error line not surfaced: $death")
        assertTrue(proc.logFile.absolutePath in death, "engine log not pointed at: $death")
        assertTrue("Fatal error" in proc.logFile.readText(), "stderr not written to the engine log")
        dir.deleteRecursively()
    }

    /**
     * A full disk makes every write of the engine log fail. The drain of stderr must go on: once it stops, the engine's pipe closes and its
     * next log line can crash it in the middle of a run.
     */
    @Test
    fun aLogThatCannotBeWrittenDoesNotStopTheDrain() {
        if (isWindows) {
            println("[skip] aLogThatCannotBeWrittenDoesNotStopTheDrain — needs a POSIX shell to fake the daemon")
            return
        }
        // 0: the disk is already full at "# stard started"; 1: it fills while the engine runs.
        for (goodFlushes in listOf(0, 1)) {
            val dir = Files.createTempDirectory("star-full-disk").toFile()
            try {
                val fake = File(dir, "stard")
                fake.writeText("#!/bin/sh\necho one >&2\necho two >&2\necho three >&2\n")
                assertTrue(fake.setExecutable(true), "could not mark fake stard executable")
                val writer = FullDiskWriter(goodFlushes)
                val lines = java.util.concurrent.CopyOnWriteArrayList<String>()
                val proc = DaemonProcess(
                    fake.absolutePath,
                    File(dir, "scratch").absolutePath,
                    openLogWriter = { writer },
                    onStderrLine = { lines.add(it) },
                )
                kotlinx.coroutines.runBlocking {
                    proc.start(this) // runBlocking returns once the drain has ended
                }
                assertEquals(listOf("one", "two", "three"), lines.toList(), "after $goodFlushes good flushes")
                assertEquals(goodFlushes + 1, writer.flushes, "the log was written to again after it failed")
                assertTrue(writer.closed, "the failed log was left open")
            } finally {
                dir.deleteRecursively()
            }
        }
    }

    /**
     * stop() and destroy() close stderr under the drain's read. The IOException that follows must not reach the uncaught-exception handler,
     * and the log must still say how the engine ended.
     */
    @Test
    fun stoppingDuringTheDrainRaisesNothingAndStillLogsTheExit() {
        if (isWindows) {
            println("[skip] stoppingDuringTheDrainRaisesNothingAndStillLogsTheExit — needs a POSIX shell to fake the daemon")
            return
        }
        val ways = mapOf<String, (DaemonProcess) -> Unit>("stop" to { it.stop(1_000) }, "destroy" to { it.destroy() })
        for ((way, end) in ways) {
            val dir = Files.createTempDirectory("star-stop-mid-read").toFile()
            val caught = java.util.concurrent.CopyOnWriteArrayList<Throwable>()
            val scope = CoroutineScope(SupervisorJob() + CoroutineExceptionHandler { _, e -> caught.add(e) })
            try {
                val fake = File(dir, "stard")
                fake.writeText("#!/bin/sh\necho one >&2\nexec sleep 30\n") // exec: no child is left holding the pipe
                assertTrue(fake.setExecutable(true), "could not mark fake stard executable")
                val gotLine = CountDownLatch(1)
                val release = CountDownLatch(1)
                val proc = DaemonProcess(
                    fake.absolutePath,
                    File(dir, "scratch").absolutePath,
                    onStderrLine = {
                        gotLine.countDown()
                        release.await(10, TimeUnit.SECONDS)
                    },
                )
                proc.start(scope)
                assertTrue(gotLine.await(10, TimeUnit.SECONDS), "$way: the fake daemon's line never arrived")
                val drain = scope.coroutineContext[Job]!!.children.single()
                end(proc) // the drain is held, so its next read is certainly of a closed stream
                release.countDown()
                runBlocking { withTimeout(20_000) { drain.join() } }
                assertEquals(emptyList(), caught.toList(), "$way: the drain threw")
                val log = proc.logFile.readText()
                assertTrue("# stard exited: status" in log, "$way: the exit was not logged: $log")
            } finally {
                scope.cancel()
                dir.deleteRecursively()
            }
        }
    }

    /** Fails from flush number [goodFlushes] + 1 on, and on close, as a buffered writer on a full disk does. */
    private class FullDiskWriter(private val goodFlushes: Int) : java.io.Writer() {
        var flushes = 0
        var closed = false

        override fun write(cbuf: CharArray, off: Int, len: Int) = Unit

        override fun flush() {
            flushes++
            if (flushes > goodFlushes) throw java.io.IOException("No space left on device")
        }

        override fun close() {
            closed = true
            throw java.io.IOException("No space left on device")
        }
    }

    /** H6: how the engine ended is told apart by its exit status, and the badge says it in words that follow the language. */
    @Test
    fun theKindOfEndFollowsTheExitStatusAndIsWordedInTheLanguage() {
        if (isWindows) {
            println("[skip] theKindOfEndFollowsTheExitStatusAndIsWordedInTheLanguage — needs a POSIX shell to fake the daemon")
            return
        }
        val expected = mapOf(
            0 to EngineFailure.EXITED, 137 to EngineFailure.OUT_OF_MEMORY, 139 to EngineFailure.CRASHED, 132 to EngineFailure.CRASHED,
            143 to EngineFailure.STOPPED, 7 to EngineFailure.STOPPED, 150 to EngineFailure.STOPPED,
        )
        for ((status, failure) in expected) {
            val dir = Files.createTempDirectory("star-end").toFile()
            try {
                val fake = File(dir, "stard")
                fake.writeText("#!/bin/sh\nexit $status\n")
                assertTrue(fake.setExecutable(true), "could not mark fake stard executable")
                val proc = DaemonProcess(fake.absolutePath, File(dir, "scratch").absolutePath, onStderrLine = {})
                kotlinx.coroutines.runBlocking {
                    proc.start(this)
                    kotlinx.coroutines.withTimeout(10_000) { while (proc.death() == null) kotlinx.coroutines.delay(20) }
                }
                assertEquals(failure, proc.death()!!.failure, "exit status $status")
            } finally {
                dir.deleteRecursively()
            }
        }
    }

    /** A client that kills sooner than the daemon gives itself cuts off an orderly stop. */
    @Test
    fun theClientWaitsLongerThanTheDaemonsOwnGrace() {
        // tests run in star-desktop/
        val swift = File("../StarCore/Sources/StarCore/StarShutdown.swift").readText()
        val seconds = Regex("""gracePeriod: TimeInterval = (\d+)""").find(swift)!!.groupValues[1].toLong()
        assertEquals(5_000L, seconds * 1000)
        assertEquals(seconds * 1000, DaemonProcess.DAEMON_GRACE_MS)
        assertEquals(8_000L, DaemonProcess.KILL_GRACE_MS)
        assertTrue(DaemonProcess.KILL_GRACE_MS > DaemonProcess.DAEMON_GRACE_MS)
    }

    @Test
    fun everyKindOfEndHasItsOwnBadgeWordsInEveryLanguage() {
        for (code in com.star.desktop.i18n.Strings.languages.map { it.code }) {
            com.star.desktop.i18n.Strings.setOverride(code)
            try {
                val words = EngineFailure.entries.map { com.star.desktop.ui.app.shortEngineFailure(it) }
                assertEquals(words.size, words.toSet().size, "$code: two kinds of end share their words: $words")
                for (w in words) assertTrue(!w.startsWith("ui."), "$code: a badge shows a missing key: $w")
            } finally {
                com.star.desktop.i18n.Strings.setOverride(null)
            }
        }
    }
}
