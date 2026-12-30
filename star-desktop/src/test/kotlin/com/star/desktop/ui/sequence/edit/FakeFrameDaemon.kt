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
import com.star.proto.FrameError
import com.star.proto.FrameInfo
import com.star.proto.FrameRef
import com.star.proto.ImageRef
import com.star.proto.MultiFrameDecisionsResponse
import com.star.proto.OutlierGroup
import com.star.proto.OutlierGroupList
import com.star.proto.RemoveReason
import com.star.proto.SessionInfo
import com.star.proto.SetAllOutliersRequest
import com.star.proto.SetOutlierDecisionsInAreaRequest
import com.star.proto.SetOutlierDecisionsRequest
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
import java.util.concurrent.atomic.AtomicInteger
import javax.imageio.ImageIO
import kotlin.concurrent.thread

/**
 * A daemon for the frame view's tests: every frame of a 100x100 sequence has [groupCount] undecided groups, id 1 over its middle and any
 * others beside it. The label map is held back until [releaseLabels] is counted down, decisions are applied and counted in the frame's
 * info, and every `Outlier.SetDecisionsInArea` request is recorded. An area covers group 1.
 */
class FakeFrameDaemon(private val groupCount: Int = 1) : AutoCloseable {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val clientToDaemonSink = PipedOutputStream()
    private val daemonIn = PipedInputStream(clientToDaemonSink, 1 shl 16)
    private val daemonToClientSink = PipedOutputStream()
    private val clientIn = PipedInputStream(daemonToClientSink, 1 shl 16)
    private val conn = StdioConnection(clientIn, clientToDaemonSink, scope)

    /** Holds back the daemon's answer to the label map request. */
    val releaseLabels = CountDownLatch(1)

    val areaRequests = CopyOnWriteArrayList<SetOutlierDecisionsInAreaRequest>()

    /** While set, a range decision is answered as if these frames failed: the others are decided. */
    @Volatile var failingAreaFrames: Set<Int> = emptySet()

    /** (frame index, group id) → what has been decided for it. */
    private val decided = ConcurrentHashMap<Pair<Int, Int>, RemoveReason>()

    /** The trashed groups of every frame, which `Outlier.ListTrash` answers with. */
    @Volatile var trash: List<OutlierGroup> = emptyList()

    /** How many group lists have been asked for. */
    val listRequests = AtomicInteger()

    /** While set, a group list is not answered until it is counted down. */
    @Volatile var holdLists: CountDownLatch? = null

    /** While set, the answer to a set-all is held until it is counted down; what it sets is set at once. */
    @Volatile var holdSetAll: CountDownLatch? = null

    /** Decide a group as something other than this client would have: the next info and list say so. */
    fun decide(frameIndex: Int, groupId: Int, reason: RemoveReason) {
        decided[frameIndex to groupId] = reason
    }

    private fun decisionOf(frameIndex: Int, groupId: Int) = decided[frameIndex to groupId] ?: RemoveReason.RR_UNDECIDED

    private fun info(frameIndex: Int): FrameInfo {
        val decisions = (1..groupCount).map { decisionOf(frameIndex, it) }
        return FrameInfo.newBuilder().setFrameIndex(frameIndex).setCleanMethod(CleanMethod.CLEAN_SELECTIVE).setOutliersLoaded(true)
            .setNumPositiveOutliers(decisions.count { it == RemoveReason.RR_USER_REMOVE })
            .setNumNegativeOutliers(decisions.count { it == RemoveReason.RR_USER_KEEP })
            .setNumUndecidedOutliers(decisions.count { it == RemoveReason.RR_UNDECIDED })
            .build()
    }

    /** Answer once [gate], if there is one, is counted down. */
    private fun replyWhen(gate: CountDownLatch?, request: Envelope, message: MessageLite) {
        if (gate == null) return reply(request, message)
        thread(isDaemon = true) {
            gate.await()
            val _ = runCatching { reply(request, message) }
        }
    }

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

    fun sequence(frameCount: Int, onError: (String) -> Unit = {}): SequenceViewModel {
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(frameCount).setImageWidth(100).setImageHeight(100).build()
        return SequenceViewModel(
            scope, info, FrameRepository { StarClient(conn) }, ProcessingRepository(scope) { null },
            OutlierRepository { StarClient(conn) }, ImageCache(), ExportRepository { null }, HorizonRepository { null },
            onError = onError,
        )
    }

    private fun answer(request: Envelope) {
        fun frame() = FrameRef.parseFrom(request.payload).frameIndex
        when (request.method) {
            "Frame.Get" -> reply(request, info(frame()))
            "Outlier.List" -> {
                val index = frame()
                val list = OutlierGroupList.newBuilder()
                for (id in 1..groupCount) {
                    val min = if (id == 1) 40 else 10 * (id - 1)
                    val max = if (id == 1) 59 else min + 7
                    list.addGroups(
                        OutlierGroup.newBuilder().setId(id).setSize(400).setShouldRemove(decisionOf(index, id))
                            .setBounds(BoundingBox.newBuilder().setMinX(min).setMinY(min).setMaxX(max).setMaxY(max)),
                    )
                }
                val gate = holdLists
                listRequests.incrementAndGet()
                replyWhen(gate, request, list.build())
            }
            "Outlier.ListTrash" -> reply(request, OutlierGroupList.newBuilder().addAllGroups(trash).build())
            "Outlier.SetDecisions" -> {
                val set = SetOutlierDecisionsRequest.parseFrom(request.payload)
                set.decisionsList.forEach { decide(set.frameIndex, it.groupId, it.decision) }
                reply(request, SetOutlierDecisionsResponse.newBuilder().setFrame(info(set.frameIndex)).build())
            }
            "Outlier.SetAll" -> {
                val set = SetAllOutliersRequest.parseFrom(request.payload)
                val reason = if (set.shouldRemove) RemoveReason.RR_USER_REMOVE else RemoveReason.RR_USER_KEEP
                for (id in 1..groupCount) {
                    if (!set.undecidedOnly || decisionOf(set.frameIndex, id) == RemoveReason.RR_UNDECIDED) decide(set.frameIndex, id, reason)
                }
                replyWhen(holdSetAll, request, SetOutlierDecisionsResponse.newBuilder().setFrame(info(set.frameIndex)).build())
            }
            "Outlier.SetDecisionsInArea" -> {
                val area = SetOutlierDecisionsInAreaRequest.parseFrom(request.payload)
                areaRequests += area
                val answer = MultiFrameDecisionsResponse.newBuilder()
                for (index in area.startIndex..area.endIndex) {
                    if (index in failingAreaFrames) {
                        answer.addErrors(FrameError.newBuilder().setFrameIndex(index).setMessage("unreadable $index"))
                    } else {
                        decide(index, 1, if (area.shouldRemove) RemoveReason.RR_USER_REMOVE else RemoveReason.RR_USER_KEEP)
                        answer.addFrames(info(index))
                    }
                }
                reply(request, answer.build())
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
        holdLists?.countDown()
        holdSetAll?.countDown()
        conn.close()
        scope.cancel()
        writer.interrupt()
        val _ = runCatching { clientToDaemonSink.close() }
        val _ = runCatching { daemonToClientSink.close() }
    }
}
