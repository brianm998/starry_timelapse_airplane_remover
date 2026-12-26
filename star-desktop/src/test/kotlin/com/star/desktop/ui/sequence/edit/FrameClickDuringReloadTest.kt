package com.star.desktop.ui.sequence.edit

import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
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
import com.star.desktop.ui.sequence.SequenceViewModel
import com.star.desktop.ui.theme.StarTheme
import com.star.proto.BoundingBox
import com.star.proto.CleanMethod
import com.star.proto.Envelope
import com.star.proto.FrameInfo
import com.star.proto.FrameRef
import com.star.proto.OutlierGroup
import com.star.proto.OutlierGroupList
import com.star.proto.RemoveReason
import com.star.proto.SessionInfo
import com.star.proto.SetOutlierDecisionsResponse
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import java.io.PipedInputStream
import java.io.PipedOutputStream
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals

/**
 * A frame's reload publishes its groups and label map while the user (or a UI test) may be pressing on the frame. The press still has to
 * count as a click: the desktop Gherkin `ui` shards lost clicks to the click detector restarting on each publication (docs/stages/s4078.md).
 */
@OptIn(ExperimentalTestApi::class)
class FrameClickDuringReloadTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val clientToDaemonSink = PipedOutputStream()
    private val daemonIn = PipedInputStream(clientToDaemonSink, 1 shl 16)
    private val daemonToClientSink = PipedOutputStream()
    private val clientIn = PipedInputStream(daemonToClientSink, 1 shl 16)
    private val conn = StdioConnection(clientIn, clientToDaemonSink, scope)
    private var probesBefore: String? = null

    @BeforeTest fun probesOn() {
        probesBefore = System.getProperty(PROBES_PROPERTY)
        System.setProperty(PROBES_PROPERTY, "true")
    }

    @AfterTest fun tearDown() {
        probesBefore?.let { System.setProperty(PROBES_PROPERTY, it) } ?: System.clearProperty(PROBES_PROPERTY)
        conn.close()
        scope.cancel()
        val _ = runCatching { clientToDaemonSink.close() }
        val _ = runCatching { daemonToClientSink.close() }
    }

    /** Frame N holds one undecided group, id N + 1, big enough to be clickable, in the same place on every frame. */
    private fun group(frame: Int): OutlierGroup = OutlierGroup.newBuilder()
        .setId(frame + 1).setSize(1000).setShouldRemove(RemoveReason.RR_UNDECIDED)
        .setBounds(BoundingBox.newBuilder().setMinX(100).setMinY(100).setMaxX(299).setMaxY(299))
        .build()

    private fun startDaemon() {
        conn.start()
        Thread {
            try {
                while (true) {
                    val env = Envelope.parseFrom(Framing.readFrame(daemonIn) ?: break)
                    if (env.kind != Envelope.Kind.REQUEST) continue
                    val answer: MessageLite? = when (env.method) {
                        "Frame.Get" -> FrameInfo.newBuilder().setFrameIndex(FrameRef.parseFrom(env.payload).frameIndex)
                            .setCleanMethod(CleanMethod.CLEAN_SELECTIVE).build()
                        "Outlier.List" ->
                            OutlierGroupList.newBuilder().addGroups(group(FrameRef.parseFrom(env.payload).frameIndex)).build()
                        "Outlier.SetDecisions" -> SetOutlierDecisionsResponse.getDefaultInstance()
                        else -> null
                    }
                    val out = Envelope.newBuilder().setId(env.id)
                    if (answer == null) out.setKind(Envelope.Kind.ERROR).setError("not under test").setErrorCode(425)
                    else out.setKind(Envelope.Kind.RESPONSE).setPayload(ByteString.copyFrom(answer.toByteArray()))
                    synchronized(daemonToClientSink) { Framing.writeFrame(daemonToClientSink, out.build().toByteArray()) }
                }
            } catch (_: Throwable) {
                // pipe closed
            }
        }.apply { isDaemon = true; start() }
    }

    private fun model(): SequenceViewModel {
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(2).setImageWidth(400).setImageHeight(400).build()
        return SequenceViewModel(
            scope, info, FrameRepository { StarClient(conn) }, ProcessingRepository(scope) { null },
            OutlierRepository { StarClient(conn) }, ImageCache(), ExportRepository { null }, HorizonRepository { null },
        )
    }

    private fun ComposeUiTest.awaitGroup(vm: SequenceViewModel, frame: Int) {
        waitUntil(timeoutMillis = 10_000) {
            vm.frameVMFor(frame).groups.value.isNotEmpty() && !vm.frameVMFor(frame).loading.value &&
                onAllNodesWithTag("outlier.first").fetchSemanticsNodes().isNotEmpty()
        }
        waitForIdle()
    }

    private fun ComposeUiTest.pressOnTheGroup() {
        val centre = onNodeWithTag("outlier.first").fetchSemanticsNode().boundsInRoot.center
        onRoot().performMouseInput { moveTo(centre); press() }
        waitForIdle()
    }

    private fun ComposeUiTest.release() {
        onRoot().performMouseInput { release() }
        waitForIdle()
    }

    @Test fun aPressHeldWhileTheGroupsAreRepublishedIsStillAClick() {
        startDaemon()
        val vm = model()
        runComposeUiTest {
            setContent { StarTheme { FrameEditView(vm) } }
            awaitGroup(vm, 0)

            pressOnTheGroup()
            vm.frameVMFor(0).groupChanged(group(0).toBuilder().setSize(1001).build())
            waitForIdle()
            release()

            assertEquals(RemoveReason.RR_USER_REMOVE, vm.frameVMFor(0).decisions.value[1], "the click was dropped")
        }
    }

    @Test fun afterMovingToAnotherFrameAClickEditsThatFrame() {
        startDaemon()
        val vm = model()
        runComposeUiTest {
            setContent { StarTheme { FrameEditView(vm) } }
            awaitGroup(vm, 0)
            vm.setCurrentIndex(1)
            waitForIdle()
            awaitGroup(vm, 1)

            pressOnTheGroup()
            release()

            assertEquals(RemoveReason.RR_USER_REMOVE, vm.frameVMFor(1).decisions.value[2], "the new frame's group was not edited")
            assertEquals(RemoveReason.RR_UNDECIDED, vm.frameVMFor(0).decisions.value[1], "the previous frame was edited")
        }
    }
}
