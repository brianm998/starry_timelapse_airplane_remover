package com.star.desktop.engine

import com.star.proto.Envelope
import com.star.proto.HelloResponse
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue

/** Start, shutdown and restart from any thread leave one engine, no false crash report and no leaked work. Fake stards are POSIX shell scripts. */
class EngineLifecycleTest {
    private val posix = !System.getProperty("os.name").orEmpty().lowercase().contains("win")

    private class Fake(val dir: File, val binary: File, private val spawned: File) {
        fun pids(): List<Long> = if (spawned.exists()) spawned.readLines().mapNotNull { it.trim().toLongOrNull() } else emptyList()
        fun handles(): List<ProcessHandle> = pids().mapNotNull { ProcessHandle.of(it).orElse(null) }.filter { it.isAlive }
    }

    /** A stard that answers Hello (if [answers]) and then, like the real one, exits normally on the next request, which is Shutdown. */
    private fun fake(answers: Boolean = true): Fake {
        val dir = Files.createTempDirectory("star-life").toFile()
        val hello = File(dir, "hello.bin")
        val reply = Envelope.newBuilder().setId(1).setKind(Envelope.Kind.RESPONSE)
            .setPayload(HelloResponse.newBuilder().setDaemonVersion("test").build().toByteString()).build()
        hello.outputStream().use { Framing.writeFrame(it, reply.toByteArray()) }
        val spawned = File(dir, "spawned")
        val bin = File(dir, "stard")
        val body = if (answers) {
            // The reply goes out only once the request has started to arrive, so its waiter is registered. The second dd takes the rest of it.
            "dd bs=1 count=1 >/dev/null 2>&1\ncat '${hello.absolutePath}'\n" +
                "dd bs=65536 count=1 >/dev/null 2>&1\ndd bs=1 count=1 >/dev/null 2>&1\nexit 0\n"
        } else {
            "exec sleep 600\n"
        }
        bin.writeText("#!/bin/sh\necho \$\$ >> '${spawned.absolutePath}'\n$body")
        assertTrue(bin.setExecutable(true))
        return Fake(dir, bin, spawned)
    }

    private fun withFake(answers: Boolean = true, block: suspend (CoroutineScope, Fake, EngineState) -> Unit) {
        if (!posix) return
        val f = fake(answers)
        val scope = CoroutineScope(Dispatchers.Default + SupervisorJob())
        try {
            val engine = EngineState(
                scope, scratchDir = File(f.dir, "scratch").absolutePath, resolveBinary = { f.binary.absolutePath },
                pingIntervalMs = 60_000, killGraceMs = 300,
            )
            runBlocking { withTimeout(60_000) { block(scope, f, engine) } }
        } finally {
            scope.cancel()
            f.handles().forEach { it.destroyForcibly() }
            f.dir.deleteRecursively()
        }
    }

    @Test
    fun sixteenConcurrentStartsSpawnOneProcess(): Unit = withFake { scope, f, engine ->
        val results = (1..16).map {
            scope.async(start = CoroutineStart.LAZY) { engine.start() to (engine.client != null) }
        }.awaitAll()
        assertEquals(List(16) { true to true }, results, "every call returns with the engine up")
        assertEquals(1, f.pids().size)
        engine.shutdown()
    }

    @Test
    fun shutdownWhileStartingKillsTheEngineWithoutFailing(): Unit = withFake(answers = false) { scope, f, engine ->
        val seen = CopyOnWriteArrayList<EngineStatus>()
        val watcher = scope.launch(Dispatchers.Unconfined) { engine.status.collect { seen.add(it) } }
        val starting = scope.async { engine.start() }
        while (f.pids().isEmpty()) delay(20)
        withTimeout(10_000) { engine.shutdown() }
        assertFalse(starting.await())
        assertEquals(EngineStatus.Disconnected, engine.status.value)
        assertTrue(seen.none { it is EngineStatus.Failed }, "$seen")
        assertTrue(f.handles().isEmpty())
        watcher.cancel()
    }

    @Test
    fun aShutdownNeverFailsTheState(): Unit = withFake { scope, _, engine ->
        assertTrue(engine.start())
        val seen = CopyOnWriteArrayList<EngineStatus>()
        val watcher = scope.launch(Dispatchers.Unconfined) { engine.status.collect { seen.add(it) } }
        engine.shutdown()
        delay(1_000) // longer than a late death report takes
        assertEquals(EngineStatus.Disconnected, engine.status.value)
        assertTrue(seen.none { it is EngineStatus.Failed }, "$seen")
        watcher.cancel()
    }

    @Test
    fun aKilledEngineFailsTheStateAndCanBeStartedAgain(): Unit = withFake { _, f, engine ->
        assertTrue(engine.start())
        f.handles().single().destroyForcibly()
        while (engine.status.value !is EngineStatus.Failed) delay(20)
        assertIs<EngineStatus.Failed>(engine.status.value)
        assertTrue(engine.start())
        assertEquals(2, f.pids().size)
        engine.shutdown()
    }

    @Test
    fun repeatedRestartsLeaveTheSameNumberOfJobs(): Unit = withFake { scope, f, engine ->
        val root: Job = scope.coroutineContext.job
        suspend fun settled(): Int {
            var last = -1
            var same = 0
            while (same < 10) {
                val now = root.children.count()
                same = if (now == last) same + 1 else 0
                last = now
                delay(50)
            }
            return last
        }
        assertTrue(engine.start())
        val afterOne = settled()
        repeat(3) { assertTrue(engine.restart()) }
        assertEquals(afterOne, settled())
        assertEquals(1, f.handles().size)
        engine.shutdown()
    }
}
