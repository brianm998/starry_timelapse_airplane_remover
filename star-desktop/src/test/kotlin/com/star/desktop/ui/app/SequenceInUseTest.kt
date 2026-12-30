package com.star.desktop.ui.app

import com.star.desktop.engine.Framing
import com.star.desktop.engine.StarClient
import com.star.desktop.engine.StdioConnection
import com.star.desktop.i18n.localized
import com.star.proto.Envelope
import com.star.proto.OpenConfigRequest
import com.star.proto.OpenSequenceRequest
import com.star.proto.OpenVideoRequest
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
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** An open the engine refuses with 423 asks, names the other client, and Open Anyway sends the open again with `open_anyway`. */
class SequenceInUseTest {
    private val home = Files.createTempDirectory("star-sequence-in-use").toFile()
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
        // Every request is refused: the opens as another star's.
        thread(isDaemon = true) {
            try {
                while (true) {
                    val env = Envelope.parseFrom(Framing.readFrame(daemonIn) ?: break)
                    received += env
                    if (env.kind != Envelope.Kind.REQUEST) continue
                    val reply = Envelope.newBuilder().setId(env.id).setKind(Envelope.Kind.ERROR)
                    if (env.method in OPENS) reply.setErrorCode(423).setError("cli") else reply.setErrorCode(500).setError("not here")
                    synchronized(toClient) { Framing.writeFrame(toClient, reply.build().toByteArray()) }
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

    private fun opens() = received.filter { it.kind == Envelope.Kind.REQUEST && it.method in OPENS }

    private suspend fun until(condition: () -> Boolean) = withTimeout(10_000) { while (!condition()) delay(5) }

    private fun refusedThenAnyway(open: (AppViewModel) -> Unit, openedAnyway: (Envelope) -> Boolean) = runBlocking {
        val scope = CoroutineScope(coroutineContext + Job())
        try {
            val vm = AppViewModel(scope, releaseCheck = { null })
            vm.engine.attachForTest(StarClient(conn))

            open(vm)
            until { vm.sequenceInUse.value != null }
            assertEquals("cli", vm.sequenceInUse.value?.client)
            assertIs<AppScreen.Initial>(vm.screen.value)
            assertNull(vm.error.value)
            assertFalse(openedAnyway(opens().single()))

            vm.openSequenceAnyway()
            assertNull(vm.sequenceInUse.value)
            until { opens().size == 2 }
            assertTrue(openedAnyway(opens()[1]))
        } finally {
            scope.cancel()
        }
    }

    @Test fun aSequence() = refusedThenAnyway({ it.openSequence(java.io.File(home, "night").path) }) {
        OpenSequenceRequest.parseFrom(it.payload).openAnyway
    }

    @Test fun aSavedConfig() = refusedThenAnyway({ it.openConfig(java.io.File(home, "config.json").path) }) {
        OpenConfigRequest.parseFrom(it.payload).openAnyway
    }

    @Test fun aVideo() = refusedThenAnyway({ it.openVideo(java.io.File(home, "night.mov").path, com.star.desktop.domain.VideoImportOptions()) }) {
        OpenVideoRequest.parseFrom(it.payload).openAnyway
    }

    @Test fun theWordsAreTheCatalogueOnesTheMacAppUses() {
        for (key in listOf("ui.sequence_in_use_title", "ui.sequence_in_use_advice", "ui.open_anyway", "sequence_client.cli", "sequence_client.gui",
                           "sequence_client.desktop", "sequence_client.unknown")) {
            assertNotEquals(key, localized(key))
        }
        assertTrue(localized("ui.sequence_in_use", localized("sequence_client.gui")).contains(localized("sequence_client.gui")))
        for (client in listOf("cli", "gui", "desktop", "unknown")) assertEquals(localized("sequence_client.$client"), sequenceClientName(client))
        assertEquals(localized("sequence_client.unknown"), sequenceClientName("someNewClient"))
    }

    private companion object {
        val OPENS = setOf("Session.OpenSequenceStream", "Session.OpenConfigStream", "Session.OpenVideo")
    }
}
