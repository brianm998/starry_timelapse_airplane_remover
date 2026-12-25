package com.star.desktop.ui.sequence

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
import com.star.proto.Envelope
import com.star.proto.FrameInfo
import com.star.proto.ImageRef
import com.star.proto.OutlierGroupList
import com.star.proto.RemoveReason
import com.star.proto.SessionInfo
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import java.awt.image.BufferedImage
import java.io.File
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.util.concurrent.ConcurrentMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CyclicBarrier
import javax.imageio.ImageIO
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

/**
 * The UI thread creates frame view models (a filmstrip or grid cell composing) while background coroutines walk them (every frame step),
 * and a frame view model's own edit log is written by clicks and read by loads. Neither may throw: a throw on a frame step ends the
 * collector that frees the label maps, for good.
 */
class ViewModelThreadingTest {
    private val failures = CopyOnWriteArrayList<Throwable>()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default + CoroutineExceptionHandler { _, e -> failures += e })
    private val clientToDaemonSink = PipedOutputStream()
    private val daemonIn = PipedInputStream(clientToDaemonSink, 1 shl 16)
    private val daemonToClientSink = PipedOutputStream()
    private val clientIn = PipedInputStream(daemonToClientSink, 1 shl 16)
    private val conn = StdioConnection(clientIn, clientToDaemonSink, scope)
    private val labels = File.createTempFile("labels", ".png").apply {
        ImageIO.write(BufferedImage(4, 4, BufferedImage.TYPE_USHORT_GRAY), "png", this)
    }

    @AfterTest fun tearDown() {
        conn.close()
        scope.cancel()
        val _ = runCatching { clientToDaemonSink.close() }
        val _ = runCatching { daemonToClientSink.close() }
        labels.delete()
    }

    /** A daemon that can load a frame's info, (empty) groups and label map; anything else is an error. */
    private fun startDaemon() {
        conn.start()
        thread(isDaemon = true) {
            try {
                while (true) {
                    val env = Envelope.parseFrom(Framing.readFrame(daemonIn) ?: break)
                    if (env.kind != Envelope.Kind.REQUEST) continue
                    val answer: MessageLite? = when (env.method) {
                        "Frame.Get" -> FrameInfo.getDefaultInstance()
                        "Outlier.List" -> OutlierGroupList.getDefaultInstance()
                        "Frame.GetOutlierLabelImage" -> ImageRef.newBuilder().setPath(labels.absolutePath).build()
                        else -> null
                    }
                    val reply = Envelope.newBuilder().setId(env.id)
                    if (answer == null) {
                        reply.setKind(Envelope.Kind.ERROR).setError("not under test").setErrorCode(404)
                    } else {
                        reply.setKind(Envelope.Kind.RESPONSE).setPayload(ByteString.copyFrom(answer.toByteArray()))
                    }
                    synchronized(daemonToClientSink) { Framing.writeFrame(daemonToClientSink, reply.build().toByteArray()) }
                }
            } catch (_: Throwable) {
                // pipe closed
            }
        }
    }

    private suspend fun until(condition: () -> Boolean): Boolean =
        withTimeoutOrNull(5_000) { while (!condition()) delay(5); true } ?: false

    @Test fun framesCanBeFetchedWhileTheIndexStepsAndLabelsAreStillReleased() = runBlocking {
        startDaemon()
        val frameCount = 30_000
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(frameCount).setImageWidth(100).setImageHeight(100).build()
        val v = SequenceViewModel(
            scope, info, FrameRepository { StarClient(conn) }, ProcessingRepository(scope) { null },
            OutlierRepository { StarClient(conn) }, ImageCache(), ExportRepository { null }, HorizonRepository { null },
        )

        val thrown = CopyOnWriteArrayList<Throwable>()
        val cells = thread {
            runCatching { for (i in 1 until frameCount) v.frameInfoFlow(i) }.onFailure { thrown += it }
        }
        var index = 10
        while (cells.isAlive) {
            index = if (index == 10) 11 else 10
            v.setCurrentIndex(index)
            Thread.sleep(1)
        }
        cells.join()
        assertTrue(thrown.isEmpty(), "fetching a view model threw: $thrown")

        v.setCurrentIndex(0)
        delay(500) // let the steps above be handled, so that none of them releases what is loaded next
        val first = v.frameVMFor(0)
        first.load(force = true)?.join()
        assertNotNull(first.labelMap.value, "the label map was not loaded")
        v.setCurrentIndex(20)
        assertTrue(until { first.labelMap.value == null }, "the label map was not released on a frame step: $failures")
        assertTrue(failures.isEmpty(), "$failures")
    }

    /** The stress test above depends on timing; this does not. */
    @Test fun theViewModelMapIsAConcurrentOne() {
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(5).setImageWidth(100).setImageHeight(100).build()
        val v = SequenceViewModel(
            scope, info, FrameRepository { null }, ProcessingRepository(scope) { null },
            OutlierRepository { null }, ImageCache(), ExportRepository { null }, HorizonRepository { null },
        )
        val map = SequenceViewModel::class.java.getDeclaredField("frameVMs").apply { isAccessible = true }.get(v)
        v.close()
        assertTrue(map is ConcurrentMap<*, *>, "frameVMs is a ${map?.javaClass}")
    }

    @Test fun decisionsCanBeMadeFromTwoThreadsAtOnce() {
        // A cancelled scope: only the bookkeeping a decision does on the caller's thread runs.
        val dead = CoroutineScope(Job().apply { cancel() })
        val vm = FrameViewModel(dead, "s", 0, OutlierRepository { null }, FrameRepository { null })
        val start = CyclicBarrier(2)
        val thrown = CopyOnWriteArrayList<Throwable>()
        val threads = List(2) {
            thread {
                start.await()
                runCatching { repeat(20_000) { n -> vm.setDecision(n % 50, RemoveReason.RR_USER_KEEP) } }.onFailure { thrown += it }
            }
        }
        threads.forEach { it.join() }
        assertTrue(thrown.isEmpty(), "a decision threw: ${thrown.firstOrNull()}")
    }
}
