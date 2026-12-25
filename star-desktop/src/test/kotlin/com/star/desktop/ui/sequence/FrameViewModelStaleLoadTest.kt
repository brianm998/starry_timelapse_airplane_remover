package com.star.desktop.ui.sequence

import com.google.protobuf.ByteString
import com.google.protobuf.MessageLite
import com.star.desktop.data.FrameRepository
import com.star.desktop.data.OutlierRepository
import com.star.desktop.engine.Framing
import com.star.desktop.engine.StarClient
import com.star.desktop.engine.StdioConnection
import com.star.proto.Envelope
import com.star.proto.FrameInfo
import com.star.proto.OutlierGroup
import com.star.proto.OutlierGroupList
import com.star.proto.RemoveReason
import com.star.proto.SetOutlierDecisionsResponse
import kotlinx.coroutines.CoroutineExceptionHandler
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
import java.util.concurrent.CountDownLatch
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * Windows `uiOutlierClickKeeps` hypothesis (docs/stages/s3594.md): a load started before a click (Remove All reloads the frame) answers
 * after it, and its older info and groups overwrote what the click had set, so the status line stayed at "0 will keep". A load that began
 * before an edit must not undo it.
 */
class FrameViewModelStaleLoadTest {
    private val failures = CopyOnWriteArrayList<Throwable>()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default + CoroutineExceptionHandler { _, e -> failures += e })
    private val clientToDaemonSink = PipedOutputStream()
    private val daemonIn = PipedInputStream(clientToDaemonSink, 1 shl 16)
    private val daemonToClientSink = PipedOutputStream()
    private val clientIn = PipedInputStream(daemonToClientSink, 1 shl 16)
    private val conn = StdioConnection(clientIn, clientToDaemonSink, scope)

    private val release = CountDownLatch(1)
    private val held = CountDownLatch(1)

    @AfterTest fun tearDown() {
        release.countDown()
        conn.close()
        scope.cancel()
        val _ = runCatching { clientToDaemonSink.close() }
        val _ = runCatching { daemonToClientSink.close() }
    }

    private fun reply(env: Envelope, msg: MessageLite) {
        val out = Envelope.newBuilder().setId(env.id).setKind(Envelope.Kind.RESPONSE).setPayload(ByteString.copyFrom(msg.toByteArray())).build()
        synchronized(daemonToClientSink) { Framing.writeFrame(daemonToClientSink, out.toByteArray()) }
    }

    /**
     * A daemon whose group 1 starts undecided with 0 groups kept. Its first answer to [holdMethod] is the stale one, sent only once [release]
     * is counted down; `Outlier.SetDecisions` answers at once with 1 group kept.
     */
    private fun startDaemon(holdMethod: String) {
        conn.start()
        var heldOnce = false
        Thread {
            try {
                while (true) {
                    val env = Envelope.parseFrom(Framing.readFrame(daemonIn) ?: break)
                    if (env.kind != Envelope.Kind.REQUEST) continue
                    val stale = FrameInfo.newBuilder().setFrameIndex(0).setNumPositiveOutliers(0).build()
                    val group = OutlierGroup.newBuilder().setId(1).setShouldRemove(RemoveReason.RR_UNDECIDED).build()
                    val answer: MessageLite? = when (env.method) {
                        "Frame.Get" -> stale
                        "Outlier.List" -> OutlierGroupList.newBuilder().addGroups(group).build()
                        "Outlier.SetDecisions" ->
                            SetOutlierDecisionsResponse.newBuilder().setFrame(FrameInfo.newBuilder().setFrameIndex(0).setNumPositiveOutliers(1)).build()
                        else -> null
                    }
                    if (answer == null) {
                        val err = Envelope.newBuilder().setId(env.id).setKind(Envelope.Kind.ERROR).setError("not under test").setErrorCode(404).build()
                        synchronized(daemonToClientSink) { Framing.writeFrame(daemonToClientSink, err.toByteArray()) }
                    } else if (env.method == holdMethod && !heldOnce) {
                        heldOnce = true
                        held.countDown()
                        Thread { release.await(); val _ = runCatching { reply(env, answer) } }.apply { isDaemon = true; start() }
                    } else {
                        reply(env, answer)
                    }
                }
            } catch (_: Throwable) {
                // pipe closed
            }
        }.apply { isDaemon = true; start() }
    }

    private fun model() = FrameViewModel(scope, "s", 0, OutlierRepository { StarClient(conn) }, FrameRepository { StarClient(conn) })

    private suspend fun until(condition: () -> Boolean): Boolean =
        withTimeoutOrNull(3_000) { while (!condition()) delay(5); true } ?: false

    @Test fun aSlowInfoResponseDoesNotOverwriteTheInfoAClickSet() = runBlocking {
        startDaemon("Frame.Get")
        val vm = model()
        val load = vm.load(force = true)
        assertTrue(held.await(3, java.util.concurrent.TimeUnit.SECONDS), "the load never asked for the frame")
        vm.setDecision(1, RemoveReason.RR_USER_KEEP)
        assertTrue(until { vm.info.value?.numPositiveOutliers == 1 }, "the click's answer was not applied")
        release.countDown()
        load?.join()
        assertEquals(1, vm.info.value?.numPositiveOutliers, "the older load response overwrote the click's info")
        assertEquals(RemoveReason.RR_USER_KEEP, vm.decisions.value[1], "the older group list overwrote the click's decision")
        assertTrue(failures.isEmpty(), "$failures")
    }

    @Test fun aSlowGroupListDoesNotOverwriteTheDecisionAClickMade() = runBlocking {
        startDaemon("Outlier.List")
        val vm = model()
        val load = vm.load(force = true)
        assertTrue(held.await(3, java.util.concurrent.TimeUnit.SECONDS), "the load never asked for the groups")
        vm.setDecision(1, RemoveReason.RR_USER_KEEP)
        assertTrue(until { vm.info.value?.numPositiveOutliers == 1 }, "the click's answer was not applied")
        release.countDown()
        load?.join()
        assertEquals(RemoveReason.RR_USER_KEEP, vm.decisions.value[1], "the older group list overwrote the click's decision")
        assertEquals(1, vm.info.value?.numPositiveOutliers)
        assertTrue(failures.isEmpty(), "$failures")
    }
}
