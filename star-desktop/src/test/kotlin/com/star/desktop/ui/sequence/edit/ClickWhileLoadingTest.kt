package com.star.desktop.ui.sequence.edit

import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.toSize
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performMouseInput
import androidx.compose.ui.test.runComposeUiTest
import com.google.protobuf.ByteString
import com.google.protobuf.MessageLite
import com.star.desktop.data.ExportRepository
import com.star.desktop.data.FrameRepository
import com.star.desktop.data.HorizonRepository
import com.star.desktop.data.ImageCache
import com.star.desktop.data.OutlierRepository
import com.star.desktop.data.ProcessingRepository
import com.star.desktop.engine.Framing
import com.star.desktop.engine.StarClient
import com.star.desktop.engine.StdioConnection
import com.star.desktop.i18n.Strings
import com.star.desktop.ui.sequence.SequenceViewModel
import com.star.desktop.ui.theme.StarTheme
import com.star.proto.BoundingBox
import com.star.proto.CleanMethod
import com.star.proto.Envelope
import com.star.proto.FrameInfo
import com.star.proto.ImageRef
import com.star.proto.OutlierGroup
import com.star.proto.OutlierGroupList
import com.star.proto.RemoveReason
import com.star.proto.SessionInfo
import com.star.proto.SetOutlierDecisionsResponse
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import java.awt.image.BufferedImage
import java.io.File
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.util.concurrent.CountDownLatch
import javax.imageio.ImageIO
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/**
 * A frame's label map loads after its groups (and again after an invalidation). One that arrived while the mouse button was held
 * restarted the tap handler, and the click was silently dropped.
 */
@OptIn(ExperimentalTestApi::class)
class ClickWhileLoadingTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val clientToDaemonSink = PipedOutputStream()
    private val daemonIn = PipedInputStream(clientToDaemonSink, 1 shl 16)
    private val daemonToClientSink = PipedOutputStream()
    private val clientIn = PipedInputStream(daemonToClientSink, 1 shl 16)
    private val conn = StdioConnection(clientIn, clientToDaemonSink, scope)

    /** Holds back the daemon's answer to the label map request. */
    private val releaseLabels = CountDownLatch(1)

    /** A 16-bit label image with group 1 over the middle of a 100x100 frame. */
    private val labels = File.createTempFile("labels", ".png").also { file ->
        file.deleteOnExit()
        val image = BufferedImage(100, 100, BufferedImage.TYPE_USHORT_GRAY)
        for (x in 40 until 60) for (y in 40 until 60) image.raster.setSample(x, y, 0, 1)
        ImageIO.write(image, "png", file)
    }

    @AfterTest fun tearDown() {
        releaseLabels.countDown()
        conn.close()
        scope.cancel()
        val _ = runCatching { clientToDaemonSink.close() }
        val _ = runCatching { daemonToClientSink.close() }
    }

    private fun send(envelope: Envelope.Builder) {
        synchronized(daemonToClientSink) { Framing.writeFrame(daemonToClientSink, envelope.build().toByteArray()) }
    }

    private fun reply(request: Envelope, message: MessageLite) =
        send(Envelope.newBuilder().setId(request.id).setKind(Envelope.Kind.RESPONSE).setPayload(ByteString.copyFrom(message.toByteArray())))

    private fun startDaemon() {
        conn.start()
        thread(isDaemon = true) {
            try {
                while (true) {
                    val request = Envelope.parseFrom(Framing.readFrame(daemonIn) ?: break)
                    if (request.kind != Envelope.Kind.REQUEST) continue
                    val group = OutlierGroup.newBuilder().setId(1).setSize(400).setShouldRemove(RemoveReason.RR_UNDECIDED)
                        .setBounds(BoundingBox.newBuilder().setMinX(40).setMinY(40).setMaxX(59).setMaxY(59))
                    when (request.method) {
                        "Frame.Get" -> reply(request, FrameInfo.newBuilder().setCleanMethod(CleanMethod.CLEAN_SELECTIVE).build())
                        "Outlier.List" -> reply(request, OutlierGroupList.newBuilder().addGroups(group).build())
                        "Outlier.SetDecisions" -> reply(request, SetOutlierDecisionsResponse.getDefaultInstance())
                        "Frame.GetOutlierLabelImage" -> thread(isDaemon = true) {
                            releaseLabels.await()
                            val _ = runCatching { reply(request, ImageRef.newBuilder().setPath(labels.path).build()) }
                        }
                        else -> send(
                            Envelope.newBuilder().setId(request.id).setKind(Envelope.Kind.ERROR).setError("not under test").setErrorCode(425),
                        )
                    }
                }
            } catch (_: Throwable) {
                // pipe closed
            }
        }
    }

    @Test fun aClickIsNotDroppedWhenTheLabelMapArrivesWhileTheButtonIsHeld() = runComposeUiTest {
        Strings.setOverride("en")
        startDaemon()
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(1).setImageWidth(100).setImageHeight(100).build()
        val vm = SequenceViewModel(
            scope, info, FrameRepository { StarClient(conn) }, ProcessingRepository(scope) { null },
            OutlierRepository { StarClient(conn) }, ImageCache(), ExportRepository { null }, HorizonRepository { null },
        )
        val frame = vm.frameVMFor(0)
        setContent { StarTheme { FrameEditView(vm, Modifier.testTag("frame")) } }
        waitUntil(timeoutMillis = 5_000) { frame.groups.value.isNotEmpty() && frame.info.value != null }
        waitForIdle()
        assertNull(frame.labelMap.value, "the label map is meant to be still on its way")

        val view = onNodeWithTag("frame")
        val middle = vm.transform.imageToCanvas(Offset(50f, 50f), view.fetchSemanticsNode().size.toSize())
        view.performMouseInput { moveTo(middle); press() }
        waitForIdle()

        releaseLabels.countDown()
        waitUntil(timeoutMillis = 5_000) { frame.labelMap.value != null }
        waitForIdle()

        view.performMouseInput { release() }
        waitForIdle()
        assertEquals(RemoveReason.RR_USER_REMOVE, frame.decisionFor(1), "the click was dropped")
    }
}
