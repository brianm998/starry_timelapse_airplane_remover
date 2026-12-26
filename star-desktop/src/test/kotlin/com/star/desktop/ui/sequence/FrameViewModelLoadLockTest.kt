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
import com.star.proto.ImageRef
import com.star.proto.OutlierGroupList
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import java.awt.image.BufferedImage
import java.io.File
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import javax.imageio.ImageIO
import kotlin.concurrent.thread
import kotlin.coroutines.CoroutineContext
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNotSame
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Loads and releases come from different threads; neither may miss the other (docs/stages/s3792.md). */
class FrameViewModelLoadLockTest {
    /**
     * Runs nothing. The first dispatch holds its caller, which is inside `load()` between cancelling the old job and storing the new
     * one, until [release] is counted down.
     */
    private class HeldDispatcher : CoroutineDispatcher() {
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        private val first = AtomicBoolean(true)

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            if (first.getAndSet(false)) {
                entered.countDown()
                release.await(10, TimeUnit.SECONDS)
            }
        }
    }

    private fun model(scope: CoroutineScope) = FrameViewModel(scope, "s", 0, OutlierRepository { null }, FrameRepository { null })

    /** Run [second] while a first forced load is being started; returns that load's job. */
    private fun duringALoad(second: (FrameViewModel) -> Unit): Job {
        val held = HeldDispatcher()
        val vm = model(CoroutineScope(SupervisorJob() + held))
        var job: Job? = null
        val a = thread { job = vm.load(force = true) }
        assertTrue(held.entered.await(5, TimeUnit.SECONDS), "the load was never dispatched")
        val b = thread { second(vm) }
        // Either it waits for the load to be started, or (unguarded) it runs through.
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
        while (b.state != Thread.State.BLOCKED && b.isAlive && System.nanoTime() < deadline) Thread.sleep(1)
        held.release.countDown()
        a.join(5_000)
        b.join(5_000)
        assertFalse(a.isAlive || b.isAlive, "a thread is stuck")
        return assertNotNull(job)
    }

    @Test fun aReleaseDuringALoadBeingStartedCancelsIt() {
        val job = duringALoad { it.releaseLabels() }
        assertTrue(job.isCancelled, "the release missed the load")
    }

    @Test fun ofTwoForcedLoadsOnlyTheLaterOneStaysAlive() {
        var later: Job? = null
        val earlier = duringALoad { later = it.load(force = true) }
        assertTrue(earlier.isCancelled, "the second load did not cancel the first")
        assertFalse(assertNotNull(later).isCancelled, "the later load was cancelled")
    }

    @Test fun releasingALoadThatNeverRanLeavesNothingLoading() {
        val held = HeldDispatcher().apply { release.countDown() }
        val scope = CoroutineScope(SupervisorJob() + held)
        val vm = model(scope)
        val first = assertNotNull(vm.load())
        vm.releaseLabels()
        assertFalse(vm.loading.value, "still loading after the release")
        val again = assertNotNull(vm.load())
        assertNotSame(first, again)
        assertFalse(again.isCancelled)
        scope.cancel()
    }

    @Test fun aLabelMapAnsweredAfterAReleaseIsNotPublished() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        val clientToDaemonSink = PipedOutputStream()
        val daemonIn = PipedInputStream(clientToDaemonSink, 1 shl 16)
        val daemonToClientSink = PipedOutputStream()
        val conn = StdioConnection(PipedInputStream(daemonToClientSink, 1 shl 16), clientToDaemonSink, scope)
        val labels = File.createTempFile("labels", ".png")
        ImageIO.write(BufferedImage(4, 4, BufferedImage.TYPE_USHORT_GRAY), "png", labels)
        val held = CountDownLatch(1)
        val release = CountDownLatch(1)
        try {
            conn.start()
            thread(isDaemon = true) {
                val _ = runCatching {
                    while (true) {
                        val env = Envelope.parseFrom(Framing.readFrame(daemonIn) ?: break)
                        if (env.kind != Envelope.Kind.REQUEST) continue
                        val answer: MessageLite = when (env.method) {
                            "Frame.Get" -> FrameInfo.getDefaultInstance()
                            "Outlier.List" -> OutlierGroupList.getDefaultInstance()
                            else -> ImageRef.newBuilder().setPath(labels.absolutePath).build()
                        }
                        if (env.method == "Frame.GetOutlierLabelImage") {
                            held.countDown()
                            release.await()
                        }
                        val reply = Envelope.newBuilder().setId(env.id).setKind(Envelope.Kind.RESPONSE)
                            .setPayload(ByteString.copyFrom(answer.toByteArray())).build()
                        Framing.writeFrame(daemonToClientSink, reply.toByteArray())
                    }
                }
            }
            val vm = FrameViewModel(scope, "s", 0, OutlierRepository { StarClient(conn) }, FrameRepository { StarClient(conn) })
            val job = assertNotNull(vm.load(force = true))
            assertTrue(held.await(5, TimeUnit.SECONDS), "the load never asked for the label image")
            vm.releaseLabels()
            release.countDown()
            withTimeout(5_000) { job.join() }
            assertNull(vm.labelMap.value, "a released load published its map")
            assertEquals(false, vm.loading.value)
        } finally {
            release.countDown()
            conn.close()
            scope.cancel()
            val _ = runCatching { clientToDaemonSink.close() }
            val _ = runCatching { daemonToClientSink.close() }
            labels.delete()
        }
    }
}
