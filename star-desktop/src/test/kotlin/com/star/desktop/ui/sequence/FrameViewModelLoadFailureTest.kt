package com.star.desktop.ui.sequence

import com.google.protobuf.ByteString
import com.google.protobuf.MessageLite
import com.star.desktop.data.FrameRepository
import com.star.desktop.data.OutlierRepository
import com.star.desktop.engine.Framing
import com.star.desktop.engine.StarClient
import com.star.desktop.engine.StarRpcException
import com.star.desktop.engine.StdioConnection
import com.star.proto.Envelope
import com.star.proto.FrameInfo
import com.star.proto.ImageRef
import com.star.proto.OutlierGroup
import com.star.proto.OutlierGroupList
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** A failed outlier load is reported and tried again; a frame with no outliers is neither. */
class FrameViewModelLoadFailureTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val clientToDaemonSink = PipedOutputStream()
    private val daemonIn = PipedInputStream(clientToDaemonSink, 1 shl 16)
    private val daemonToClientSink = PipedOutputStream()
    private val clientIn = PipedInputStream(daemonToClientSink, 1 shl 16)
    private val conn = StdioConnection(clientIn, clientToDaemonSink, scope)

    private val errors = CopyOnWriteArrayList<String>()
    private val listCalls = AtomicInteger()

    @AfterTest fun tearDown() {
        conn.close()
        scope.cancel()
        val _ = runCatching { clientToDaemonSink.close() }
        val _ = runCatching { daemonToClientSink.close() }
    }

    private fun send(env: Envelope.Builder) =
        synchronized(daemonToClientSink) { Framing.writeFrame(daemonToClientSink, env.build().toByteArray()) }

    /** A daemon that answers `Outlier.List` with [list] (by call number, from 1): a message, or an error code. */
    private fun startDaemon(list: (Int) -> Any) {
        conn.start()
        Thread {
            try {
                while (true) {
                    val env = Envelope.parseFrom(Framing.readFrame(daemonIn) ?: break)
                    if (env.kind != Envelope.Kind.REQUEST) continue
                    val answer: Any = when (env.method) {
                        "Frame.Get" -> FrameInfo.getDefaultInstance()
                        "Outlier.List" -> list(listCalls.incrementAndGet())
                        else -> StarRpcException.NOT_READY
                    }
                    val reply = Envelope.newBuilder().setId(env.id)
                    if (answer is MessageLite) {
                        send(reply.setKind(Envelope.Kind.RESPONSE).setPayload(ByteString.copyFrom(answer.toByteArray())))
                    } else {
                        send(reply.setKind(Envelope.Kind.ERROR).setError("boom").setErrorCode(answer as Int))
                    }
                }
            } catch (_: Throwable) {
                // pipe closed
            }
        }.apply { isDaemon = true; start() }
    }

    private val oneGroup = OutlierGroupList.newBuilder().addGroups(OutlierGroup.newBuilder().setId(7)).build()

    private fun model(frame: Int, failures: LoadFailures) =
        FrameViewModel(scope, "s", frame, OutlierRepository { StarClient(conn) }, FrameRepository { StarClient(conn) }, errors::add, failures)

    @Test fun aFailedLoadIsReportedAndTheNextOneFetches() = runBlocking {
        startDaemon { call -> if (call == 1) 0 else oneGroup }
        val vm = model(0, LoadFailures(errors::add))
        vm.ensureLoaded()
        assertEquals(1, errors.size, "$errors")
        assertTrue("boom" in errors.single(), errors.single())
        assertEquals(1, listCalls.get(), "a failed load must not retry by itself")
        vm.ensureLoaded()
        assertEquals(listOf(7), vm.groups.value.map { it.id })
        vm.ensureLoaded()
        assertEquals(2, listCalls.get())
        assertEquals(1, errors.size, "$errors")
    }

    @Test fun oneFailureIsReportedOnceForAllFramesUntilALoadWorks() = runBlocking {
        startDaemon { call -> if (call == 3) oneGroup else 0 }
        val failures = LoadFailures(errors::add)
        model(0, failures).ensureLoaded()
        model(1, failures).ensureLoaded()
        assertEquals(1, errors.size, "$errors")
        model(2, failures).ensureLoaded()
        model(3, failures).ensureLoaded()
        assertEquals(2, errors.size, "$errors")
    }

    @Test fun aFrameWithNoOutliersShowsNoneAndReportsNothing() = runBlocking {
        startDaemon { OutlierGroupList.getDefaultInstance() }
        val vm = model(0, LoadFailures(errors::add))
        vm.ensureLoaded()
        vm.ensureLoaded()
        assertTrue(vm.groups.value.isEmpty())
        assertTrue(errors.isEmpty(), "$errors")
        assertEquals(1, listCalls.get())
    }

    @Test fun outliersNotReadyYetAreNoneAndNotAFailure() = runBlocking {
        startDaemon { StarRpcException.NOT_READY }
        val vm = model(0, LoadFailures(errors::add))
        vm.ensureLoaded()
        assertTrue(vm.groups.value.isEmpty())
        assertTrue(errors.isEmpty(), "$errors")
    }
}
