package com.star.desktop.ui.sequence.edit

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
import com.star.proto.BoundingBox
import com.star.proto.CleanMethod
import com.star.proto.Envelope
import com.star.proto.FrameInfo
import com.star.proto.FrameRef
import com.star.proto.ImageRef
import com.star.proto.MultiFrameDecisionsResponse
import com.star.proto.OutlierGroup
import com.star.proto.OutlierGroupList
import com.star.proto.RemoveReason
import com.star.proto.SessionInfo
import com.star.proto.SetOutlierDecisionsInAreaRequest
import com.star.proto.SetOutlierDecisionsResponse
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import java.awt.image.BufferedImage
import java.io.File
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import javax.imageio.ImageIO
import kotlin.concurrent.thread

/**
 * A daemon for the frame view's tests: every frame of a 100x100 sequence has one undecided group, id 1, over its middle. The label map
 * is held back until [releaseLabels] is counted down, and every `Outlier.SetDecisionsInArea` request is recorded and applied.
 */
class FakeFrameDaemon : AutoCloseable {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val clientToDaemonSink = PipedOutputStream()
    private val daemonIn = PipedInputStream(clientToDaemonSink, 1 shl 16)
    private val daemonToClientSink = PipedOutputStream()
    private val clientIn = PipedInputStream(daemonToClientSink, 1 shl 16)
    private val conn = StdioConnection(clientIn, clientToDaemonSink, scope)

    /** Holds back the daemon's answer to the label map request. */
    val releaseLabels = CountDownLatch(1)

    val areaRequests = CopyOnWriteArrayList<SetOutlierDecisionsInAreaRequest>()

    /** frame index → what an area request has decided for its group. */
    private val decided = ConcurrentHashMap<Int, RemoveReason>()

    /** A 16-bit label image with group 1 over the middle of the frame. */
    private val labels = File.createTempFile("labels", ".png").also { file ->
        file.deleteOnExit()
        val image = BufferedImage(100, 100, BufferedImage.TYPE_USHORT_GRAY)
        for (x in 40 until 60) for (y in 40 until 60) image.raster.setSample(x, y, 0, 1)
        ImageIO.write(image, "png", file)
    }

    /**
     * Replies, written by one thread that lives as long as the daemon: a pipe whose last writing thread has ended reads as broken.
     */
    private val replies = LinkedBlockingQueue<ByteArray>()
    private val writer = thread(isDaemon = true) {
        try {
            while (true) Framing.writeFrame(daemonToClientSink, replies.take())
        } catch (_: Throwable) {
            // closed
        }
    }

    init {
        conn.start()
        thread(isDaemon = true) {
            try {
                while (true) {
                    val request = Envelope.parseFrom(Framing.readFrame(daemonIn) ?: break)
                    if (request.kind == Envelope.Kind.REQUEST) answer(request)
                }
            } catch (_: Throwable) {
                // pipe closed
            }
        }
    }

    fun sequence(frameCount: Int): SequenceViewModel {
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(frameCount).setImageWidth(100).setImageHeight(100).build()
        return SequenceViewModel(
            scope, info, FrameRepository { StarClient(conn) }, ProcessingRepository(scope) { null },
            OutlierRepository { StarClient(conn) }, ImageCache(), ExportRepository { null }, HorizonRepository { null },
        )
    }

    private fun answer(request: Envelope) {
        fun frame() = FrameRef.parseFrom(request.payload).frameIndex
        when (request.method) {
            "Frame.Get" -> reply(request, FrameInfo.newBuilder().setFrameIndex(frame()).setCleanMethod(CleanMethod.CLEAN_SELECTIVE).build())
            "Outlier.List" -> {
                val group = OutlierGroup.newBuilder().setId(1).setSize(400).setShouldRemove(decided[frame()] ?: RemoveReason.RR_UNDECIDED)
                    .setBounds(BoundingBox.newBuilder().setMinX(40).setMinY(40).setMaxX(59).setMaxY(59))
                reply(request, OutlierGroupList.newBuilder().addGroups(group).build())
            }
            "Outlier.SetDecisions" -> reply(request, SetOutlierDecisionsResponse.getDefaultInstance())
            "Outlier.SetDecisionsInArea" -> {
                val area = SetOutlierDecisionsInAreaRequest.parseFrom(request.payload)
                areaRequests += area
                decided[area.startIndex] = if (area.shouldRemove) RemoveReason.RR_USER_REMOVE else RemoveReason.RR_USER_KEEP
                reply(request, MultiFrameDecisionsResponse.getDefaultInstance())
            }
            "Frame.GetOutlierLabelImage" -> thread(isDaemon = true) {
                releaseLabels.await()
                val _ = runCatching { reply(request, ImageRef.newBuilder().setPath(labels.path).build()) }
            }
            else -> send(Envelope.newBuilder().setId(request.id).setKind(Envelope.Kind.ERROR).setError("not under test").setErrorCode(425))
        }
    }

    private fun send(envelope: Envelope.Builder) {
        replies.put(envelope.build().toByteArray())
    }

    private fun reply(request: Envelope, message: MessageLite) =
        send(Envelope.newBuilder().setId(request.id).setKind(Envelope.Kind.RESPONSE).setPayload(ByteString.copyFrom(message.toByteArray())))

    override fun close() {
        releaseLabels.countDown()
        conn.close()
        scope.cancel()
        writer.interrupt()
        val _ = runCatching { clientToDaemonSink.close() }
        val _ = runCatching { daemonToClientSink.close() }
    }
}
