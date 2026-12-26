package com.star.desktop.ui.app

import com.google.protobuf.ByteString
import com.star.desktop.engine.Framing
import com.star.desktop.engine.StarClient
import com.star.desktop.engine.StdioConnection
import com.star.proto.Envelope
import com.star.proto.OpenProgress
import com.star.proto.SessionInfo
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNull

/** File > Open while the loading screen is up: the first open is cancelled, and nothing it answers afterwards touches the second. */
class OpenWhileOpeningTest {
    private val home = Files.createTempDirectory("star-open-while-opening").toFile()
    private val realHome = System.getProperty("user.home")
    private val realStard = System.getProperty("star.stard.path")

    private val toDaemon = PipedOutputStream()
    private val daemonIn = PipedInputStream(toDaemon, 1 shl 16)
    private val toClient = PipedOutputStream()
    private val clientIn = PipedInputStream(toClient, 1 shl 16)
    private val conn = StdioConnection(clientIn, toDaemon)
    private val received = CopyOnWriteArrayList<Envelope>()

    @BeforeTest fun setUp() {
        System.setProperty("user.home", home.absolutePath)
        // The view model's engine looks for a stard when it is built, and a test machine may have none. It is never started.
        val stard = java.io.File(home, "stard").apply { createNewFile(); setExecutable(true) }
        System.setProperty("star.stard.path", stard.absolutePath)
        conn.start()
        // Opens are left unanswered, for the test to answer; anything else is refused.
        thread(isDaemon = true) {
            try {
                while (true) {
                    val env = Envelope.parseFrom(Framing.readFrame(daemonIn) ?: break)
                    received += env
                    if (env.kind == Envelope.Kind.REQUEST && env.method != OPEN) {
                        send(Envelope.newBuilder().setId(env.id).setKind(Envelope.Kind.ERROR).setErrorCode(500).setError("not here"))
                    }
                }
            } catch (_: java.io.IOException) {
                // the pipe closed at the end of the test
            }
        }
    }

    @AfterTest fun tearDown() {
        conn.close()
        toDaemon.close()
        toClient.close()
        System.setProperty("user.home", realHome)
        if (realStard == null) System.clearProperty("star.stard.path") else System.setProperty("star.stard.path", realStard)
        home.deleteRecursively()
    }

    private fun send(envelope: Envelope.Builder) = synchronized(toClient) { Framing.writeFrame(toClient, envelope.build().toByteArray()) }

    private fun item(id: Long, progress: OpenProgress.Builder) =
        send(Envelope.newBuilder().setId(id).setKind(Envelope.Kind.STREAM_ITEM).setPayload(ByteString.copyFrom(progress.build().toByteArray())))

    private fun opens() = received.filter { it.kind == Envelope.Kind.REQUEST && it.method == OPEN }

    private suspend fun until(condition: () -> Boolean) = withTimeout(10_000) { while (!condition()) delay(5) }

    /** Open A, then B over it; once A has been cancelled, [lateAnswer] answers it, and B must be left loading. */
    private fun openTwice(lateAnswer: (Long) -> Unit) = runBlocking {
        val scope = CoroutineScope(coroutineContext + Job())
        try {
            val vm = AppViewModel(scope, releaseCheck = { null })
            vm.engine.attachForTest(StarClient(conn)) // before the first suspension, so the engine's own start finds nothing to do

            vm.openSequence(java.io.File(home, "first").path)
            until { opens().size == 1 }
            val first = opens()[0].id

            vm.openSequence(java.io.File(home, "second").path)
            until { opens().size == 2 && received.any { it.kind == Envelope.Kind.CANCEL && it.id == first } }
            val second = opens()[1].id

            lateAnswer(first)
            // The connection reads in order: once the second's progress shows, the late answer has been dealt with.
            item(second, OpenProgress.newBuilder().setConfigWritten(java.io.File(home, "second.json").path))
            until { vm.recentFiles.value.any { it.endsWith("second.json") } }
            delay(100)

            val screen = assertIs<AppScreen.Opening>(vm.screen.value)
            assertEquals("second", screen.progress.name)
            assertNull(vm.error.value)
        } finally {
            scope.cancel()
        }
    }

    @Test fun aLateFailureOfTheFirstOpenLeavesTheSecondLoading() = openTwice { first ->
        send(Envelope.newBuilder().setId(first).setKind(Envelope.Kind.ERROR).setErrorCode(500).setError("the first one failed"))
    }

    @Test fun aLateSuccessOfTheFirstOpenIsNotApplied() = openTwice { first ->
        item(first, OpenProgress.newBuilder().setDone(SessionInfo.newBuilder().setSessionId("first").setFrameCount(3)))
        send(Envelope.newBuilder().setId(first).setKind(Envelope.Kind.STREAM_END))
    }

    private companion object {
        const val OPEN = "Session.OpenSequenceStream"
    }
}
