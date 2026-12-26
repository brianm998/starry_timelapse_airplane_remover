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
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.util.concurrent.CountDownLatch
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * Remove All / Keep All / Clear Undecided say they are done with the frame's counts, then reload. The decisions a click reads must already
 * match the counts while that reload is still on its way (docs/stages/s4078.md).
 */
class FrameViewModelSetAllTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val clientToDaemonSink = PipedOutputStream()
    private val daemonIn = PipedInputStream(clientToDaemonSink, 1 shl 16)
    private val daemonToClientSink = PipedOutputStream()
    private val clientIn = PipedInputStream(daemonToClientSink, 1 shl 16)
    private val conn = StdioConnection(clientIn, clientToDaemonSink, scope)

    private val release = CountDownLatch(1)

    @AfterTest fun tearDown() {
        release.countDown()
        conn.close()
        scope.cancel()
        val _ = runCatching { clientToDaemonSink.close() }
        val _ = runCatching { daemonToClientSink.close() }
    }

    private fun group(id: Int, reason: RemoveReason) = OutlierGroup.newBuilder().setId(id).setShouldRemove(reason).build()

    private val before = listOf(
        group(1, RemoveReason.RR_UNDECIDED), group(2, RemoveReason.RR_USER_KEEP), group(3, RemoveReason.RR_CLASSIFIER_REMOVE),
    )

    private fun reply(env: Envelope, msg: MessageLite) {
        val out = Envelope.newBuilder().setId(env.id).setKind(Envelope.Kind.RESPONSE).setPayload(ByteString.copyFrom(msg.toByteArray())).build()
        synchronized(daemonToClientSink) { Framing.writeFrame(daemonToClientSink, out.toByteArray()) }
    }

    /** The first `Outlier.List` answers at once; the reload's is held until [release]. `Outlier.SetAll` answers with 7 groups to remove. */
    private fun startDaemon() {
        conn.start()
        Thread {
            var lists = 0
            try {
                while (true) {
                    val env = Envelope.parseFrom(Framing.readFrame(daemonIn) ?: break)
                    if (env.kind != Envelope.Kind.REQUEST) continue
                    val list = OutlierGroupList.newBuilder().addAllGroups(before).build()
                    when (env.method) {
                        "Outlier.List" ->
                            if (++lists == 1) reply(env, list)
                            else Thread { release.await(); val _ = runCatching { reply(env, list) } }.apply { isDaemon = true; start() }
                        "Outlier.SetAll" ->
                            reply(env, SetOutlierDecisionsResponse.newBuilder().setFrame(FrameInfo.newBuilder().setNumPositiveOutliers(7)).build())
                        else -> {
                            val err = Envelope.newBuilder().setId(env.id).setKind(Envelope.Kind.ERROR).setError("not under test").setErrorCode(425).build()
                            synchronized(daemonToClientSink) { Framing.writeFrame(daemonToClientSink, err.toByteArray()) }
                        }
                    }
                }
            } catch (_: Throwable) {
                // pipe closed
            }
        }.apply { isDaemon = true; start() }
    }

    private suspend fun until(condition: () -> Boolean): Boolean =
        withTimeoutOrNull(3_000) { while (!condition()) delay(5); true } ?: false

    /** Load the groups, do [edit], and return the decisions as they stand the moment the new counts show. */
    private fun decisionsAfter(edit: (FrameViewModel) -> Unit): Map<Int, RemoveReason> = runBlocking {
        startDaemon()
        val vm = FrameViewModel(scope, "s", 0, OutlierRepository { StarClient(conn) }, FrameRepository { StarClient(conn) })
        vm.load()?.join()
        edit(vm)
        assertTrue(until { vm.info.value?.numPositiveOutliers == 7 }, "the edit's counts were not applied")
        vm.decisions.value
    }

    @Test fun removeAllHasSetTheDecisionsByTheTimeItsCountsShow() {
        val decisions = decisionsAfter { it.removeAll() }
        assertEquals((1..3).associateWith { RemoveReason.RR_USER_REMOVE }, decisions)
    }

    @Test fun keepAllHasSetTheDecisionsByTheTimeItsCountsShow() {
        val decisions = decisionsAfter { it.keepAll() }
        assertEquals((1..3).associateWith { RemoveReason.RR_USER_KEEP }, decisions)
    }

    @Test fun clearUndecidedChangesOnlyTheUndecidedGroups() {
        val decisions = decisionsAfter { it.clearUndecided() }
        assertEquals(
            mapOf(1 to RemoveReason.RR_USER_KEEP, 2 to RemoveReason.RR_USER_KEEP, 3 to RemoveReason.RR_CLASSIFIER_REMOVE),
            decisions,
        )
    }
}
