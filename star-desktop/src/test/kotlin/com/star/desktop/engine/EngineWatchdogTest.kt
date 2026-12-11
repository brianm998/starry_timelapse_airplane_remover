package com.star.desktop.engine

import com.star.desktop.i18n.localized
import com.star.proto.Envelope
import com.star.proto.HelloResponse
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import java.io.File
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** A hung engine is noticed (Hello timeout, heartbeat) and killed after a grace period. Fake stards are POSIX shell scripts. */
class EngineWatchdogTest {
    private val posix = !System.getProperty("os.name").orEmpty().lowercase().contains("win")

    private class Fake(val dir: File, val pidFile: File, val binary: File) {
        fun alive(): Boolean {
            val pid = pidFile.takeIf { it.exists() }?.readText()?.trim()?.toLongOrNull() ?: return false
            return ProcessHandle.of(pid).map { it.isAlive }.orElse(false)
        }
    }

    private fun fake(answerHelloFirst: Boolean): Fake {
        val dir = Files.createTempDirectory("star-wd").toFile()
        val hello = File(dir, "hello.bin")
        val reply = Envelope.newBuilder().setId(1).setKind(Envelope.Kind.RESPONSE)
            .setPayload(HelloResponse.newBuilder().setDaemonVersion("test").build().toByteString()).build()
        hello.outputStream().use { Framing.writeFrame(it, reply.toByteArray()) }
        val pid = File(dir, "pid")
        val bin = File(dir, "stard")
        bin.writeText(
            "#!/bin/sh\necho \$\$ > '${pid.absolutePath}'\ntrap '' TERM\n" +
                (if (answerHelloFirst) "cat '${hello.absolutePath}'\n" else "") + "while :; do sleep 1; done\n",
        )
        assertTrue(bin.setExecutable(true))
        return Fake(dir, pid, bin)
    }

    private fun state(scope: CoroutineScope, f: Fake, hello: Long = 60_000) = EngineState(
        scope, scratchDir = File(f.dir, "scratch").absolutePath, binaryPath = f.binary.absolutePath,
        helloTimeoutMs = hello, pingIntervalMs = 200, pingTimeoutMs = 500, killGraceMs = 300,
    )

    private fun <T> withScope(block: suspend (CoroutineScope) -> T): T {
        val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
        try {
            return runBlocking { block(scope) }
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun helloThatNeverComesFailsAsNotRespondingAndKillsTheEngine() {
        if (!posix) return
        val f = fake(answerHelloFirst = false)
        try {
            withScope { scope ->
                val engine = state(scope, f, hello = 500)
                val ok = withTimeout(10_000) { engine.start() }
                assertFalse(ok)
                val s = engine.status.value as EngineStatus.Failed
                assertEquals(EngineFailure.NOT_RESPONDING, s.failure)
                assertEquals(localized("ui.engine_death.not_responding"), s.message)
                assertFalse(f.alive(), "the engine should have been killed")
            }
        } finally {
            f.dir.deleteRecursively()
        }
    }

    @Test
    fun anEngineThatStopsAnsweringIsDeclaredNotResponding() {
        if (!posix) return
        val f = fake(answerHelloFirst = true)
        try {
            withScope { scope ->
                val engine = state(scope, f)
                assertTrue(withTimeout(10_000) { engine.start() })
                assertTrue(engine.status.value is EngineStatus.Connected)
                withTimeout(5_000) { while (engine.status.value !is EngineStatus.Failed) delay(50) }
                // let the exit-137 death land: it must not overwrite the status
                withTimeout(5_000) { while (f.alive()) delay(50) }
                delay(2_500)
                val s = engine.status.value as EngineStatus.Failed
                assertEquals(EngineFailure.NOT_RESPONDING, s.failure)
                assertEquals(localized("ui.engine_death.not_responding"), s.message)
            }
        } finally {
            f.dir.deleteRecursively()
        }
    }

    @Test
    fun shutdownOfAHungEngineReturnsAndKillsIt() {
        if (!posix) return
        val f = fake(answerHelloFirst = true)
        try {
            withScope { scope ->
                val engine = EngineState(
                    scope, scratchDir = File(f.dir, "scratch").absolutePath, binaryPath = f.binary.absolutePath,
                    pingIntervalMs = 60_000, killGraceMs = 300,
                )
                assertTrue(withTimeout(10_000) { engine.start() })
                val began = System.nanoTime()
                withTimeout(3_000) { engine.shutdown() } // Daemon.Shutdown is never answered
                assertTrue((System.nanoTime() - began) / 1_000_000 < 3_000)
                assertFalse(f.alive(), "the engine should have been killed")
            }
        } finally {
            f.dir.deleteRecursively()
        }
    }

    @Test
    fun anAnsweringEngineStaysConnected() {
        var pings = 0
        var declared = false
        runBlocking {
            val job = launch(Dispatchers.Default) {
                EngineWatchdog(ping = { pings++ }, intervalMs = 20, timeoutMs = 200) { declared = true }.run()
            }
            delay(500)
            job.cancel()
        }
        assertTrue(pings > 5, "pinged $pings times")
        assertFalse(declared)
    }
}
