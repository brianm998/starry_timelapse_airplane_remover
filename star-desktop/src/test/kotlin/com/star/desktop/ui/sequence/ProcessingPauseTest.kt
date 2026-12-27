package com.star.desktop.ui.sequence

import androidx.compose.runtime.collectAsState
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasTextExactly
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.runComposeUiTest
import com.google.protobuf.ByteString
import com.star.desktop.data.ExportRepository
import com.star.desktop.data.FrameRepository
import com.star.desktop.data.HorizonRepository
import com.star.desktop.data.ImageCache
import com.star.desktop.data.OutlierRepository
import com.star.desktop.data.ProcessingRepository
import com.star.desktop.domain.InteractionMode
import com.star.desktop.domain.MenuBarStatus
import com.star.desktop.domain.ProcessingHeadline
import com.star.desktop.engine.Framing
import com.star.desktop.engine.StarClient
import com.star.desktop.engine.StdioConnection
import com.star.desktop.i18n.localized
import com.star.desktop.ui.dialogs.RunControls
import com.star.proto.CancelResponse
import com.star.proto.Envelope
import com.star.proto.PauseResponse
import com.star.proto.ProgressEvent
import com.star.proto.ResumeResponse
import com.star.proto.SessionInfo
import com.star.proto.StepProgress
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Pause / Resume Processing (macOS `ProcessingPauseTests`): the view model against a fake daemon, the dialog's second button, and the button
 * under the frame, which is a blue Resume while the run is paused.
 */
@OptIn(ExperimentalTestApi::class)
class ProcessingPauseTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val clientToDaemonSink = PipedOutputStream()
    private val daemonIn = PipedInputStream(clientToDaemonSink, 1 shl 16)
    private val daemonToClientSink = PipedOutputStream()
    private val clientIn = PipedInputStream(daemonToClientSink, 1 shl 16)
    private val conn = StdioConnection(clientIn, clientToDaemonSink, scope)

    /** Every method the client called, in order, apart from the progress subscription every view model opens as it is made. */
    private val methods = CopyOnWriteArrayList<String>()
    private lateinit var processing: ProcessingRepository

    @AfterTest fun tearDown() {
        conn.close()
        scope.cancel()
        val _ = runCatching { clientToDaemonSink.close() }
        val _ = runCatching { daemonToClientSink.close() }
    }

    private fun report(paused: Boolean) = processing.fold(
        ProgressEvent.newBuilder().setStepProgress(StepProgress.newBuilder().setPaused(paused).setGraphBuilt(true)).build(),
    )

    /** A daemon that pauses and resumes, and says so in a step report as `stard` does. */
    private fun startDaemon() {
        conn.start()
        Thread {
            try {
                while (true) {
                    val env = Envelope.parseFrom(Framing.readFrame(daemonIn) ?: break)
                    if (env.kind != Envelope.Kind.REQUEST) continue
                    if (env.method != "Processing.StreamProgress") methods += env.method
                    val payload = when (env.method) {
                        "Processing.Pause" -> PauseResponse.newBuilder().setPaused(true).build().toByteArray().also { report(true) }
                        "Processing.Resume" -> ResumeResponse.getDefaultInstance().toByteArray().also { report(false) }
                        "Processing.Cancel" -> CancelResponse.getDefaultInstance().toByteArray()
                        else -> null
                    }
                    val reply = if (payload == null) {
                        Envelope.newBuilder().setId(env.id).setKind(Envelope.Kind.ERROR).setError("not under test").setErrorCode(404)
                    } else {
                        Envelope.newBuilder().setId(env.id).setKind(Envelope.Kind.RESPONSE).setPayload(ByteString.copyFrom(payload))
                    }.build()
                    synchronized(daemonToClientSink) { Framing.writeFrame(daemonToClientSink, reply.toByteArray()) }
                }
            } catch (_: Throwable) {
                // pipe closed
            }
        }.apply { isDaemon = true; start() }
    }

    /** A view model with a run going. */
    private fun running(): SequenceViewModel {
        startDaemon()
        processing = ProcessingRepository(scope) { StarClient(conn) }
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(5).setImageWidth(100).setImageHeight(100).build()
        val vm = SequenceViewModel(
            scope, info, FrameRepository { null }, processing, OutlierRepository { null }, ImageCache(), ExportRepository { null }, HorizonRepository { null },
        )
        runBlocking { processing.startClaimedRun { true } }
        report(false)
        return vm
    }

    private fun until(condition: () -> Boolean): Boolean =
        runBlocking { withTimeoutOrNull(5_000) { while (!condition()) delay(5); true } ?: false }

    /**
     * Waits for the tagged button to read [text]. The view model changes on [Dispatchers.Default] and the button follows it only when it
     * recomposes, so waiting on the view model is not enough before looking at the button.
     */
    private fun ComposeUiTest.waitForText(tag: String, text: String) = waitUntil(timeoutMillis = 5_000) {
        onAllNodes(hasTestTag(tag) and hasTextExactly(text), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
    }

    @Test fun pauseAsksTheDaemonAndResumeCarriesOn() {
        val vm = running()
        assertFalse(vm.isPaused.value)

        vm.pauseProcessing()
        assertTrue(until { vm.isPaused.value }, "not paused: $methods")
        assertTrue(vm.isProcessing.value, "a paused run is still a run")
        assertEquals(listOf("Processing.Pause"), methods.toList())

        vm.resumeProcessing()
        assertTrue(until { !vm.isPaused.value }, "still paused: $methods")
        assertTrue(vm.isProcessing.value)
        assertEquals(listOf("Processing.Pause", "Processing.Resume"), methods.toList())
    }

    @Test fun stopWhilePausedCancelsTheRun() {
        val vm = running()
        vm.pauseProcessing()
        assertTrue(until { vm.isPaused.value })

        vm.cancelProcessing()

        assertTrue(until { "Processing.Cancel" in methods && !vm.isProcessing.value && !vm.isPaused.value }, "$methods")
        assertFalse("Processing.Resume" in methods, "a stop is not a resume first: $methods")
    }

    @Test fun theDialogsSecondButtonTogglesAndStopStaysStop() = runComposeUiTest {
        val vm = running()
        setContent {
            val paused = vm.isPaused.collectAsState().value
            RunControls(paused, vm::cancelProcessing, vm::pauseProcessing, vm::resumeProcessing)
        }
        val button = onNodeWithTag("processing.pause", useUnmergedTree = true)
        button.assertTextEquals(localized("ui.pause_processing"))
        button.performClick()
        waitForText("processing.pause", localized("ui.resume_processing"))
        onNodeWithTag("processing.stop", useUnmergedTree = true).assertTextEquals(localized("ui.stop_processing"))
        button.performClick()
        waitForText("processing.pause", localized("ui.pause_processing"))
    }

    @Test fun underTheFrameStopIsABlueResumeWhilePaused() = runComposeUiTest {
        val vm = running()
        setContent { ProcessingStatus(vm, InteractionMode.EDIT) }
        val button = onNodeWithTag("processing.stop_or_resume", useUnmergedTree = true)
        /** The button's ground, left of its text. */
        fun ground(): Color = button.captureToImage().toPixelMap().let { it[2, it.height / 2] }

        button.assertTextEquals(localized("ui.stop"))
        val red = ground()
        assertTrue(red.red > red.blue + 0.3f, "Stop is red: $red")

        vm.pauseProcessing()
        waitForText("processing.stop_or_resume", localized("ui.resume"))
        val blue = ground()
        assertTrue(blue.blue > blue.red + 0.3f, "Resume is blue: $blue")

        button.performClick()
        waitForText("processing.stop_or_resume", localized("ui.stop"))
        assertTrue(vm.isProcessing.value, "Resume does not stop the run")
        assertFalse("Processing.Cancel" in methods, "$methods")

        button.performClick()
        waitUntil(timeoutMillis = 5_000) { !vm.isProcessing.value }
        waitUntil(timeoutMillis = 5_000) { "Processing.Cancel" in methods }
    }

    @Test fun theHeadlineAndTheTraySayPaused() {
        assertEquals(localized("ui.paused"), ProcessingHeadline.text(emptyList(), null, true, 1, 5, paused = true))
        val status = MenuBarStatus.of("night", true, false, 0f, emptyList(), null, true, null, 1, 5, { null }, paused = true)
        assertEquals(localized("ui.paused"), (status as MenuBarStatus.Processing).stage)
    }
}
