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
import com.star.proto.OutlierGroup
import com.star.proto.OutlierGroupList
import com.star.proto.RemoveReason
import com.star.proto.SessionInfo
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import java.awt.image.BufferedImage
import java.io.File
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.util.concurrent.CopyOnWriteArrayList
import javax.imageio.ImageIO
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** The client holds a frame's outliers only while it is near the screen, and a closed sequence leaves no pictures behind. */
class OffScreenReleaseTest {
    private val failures = CopyOnWriteArrayList<Throwable>()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default + CoroutineExceptionHandler { _, e -> failures += e })
    private val clientToDaemonSink = PipedOutputStream()
    private val daemonIn = PipedInputStream(clientToDaemonSink, 1 shl 16)
    private val daemonToClientSink = PipedOutputStream()
    private val clientIn = PipedInputStream(daemonToClientSink, 1 shl 16)
    private val conn = StdioConnection(clientIn, clientToDaemonSink, scope)

    private val picture = File.createTempFile("released", ".png").also {
        it.deleteOnExit()
        ImageIO.write(BufferedImage(4, 4, BufferedImage.TYPE_INT_RGB), "png", it)
    }

    init {
        conn.start()
        Thread {
            try {
                while (true) {
                    val env = Envelope.parseFrom(Framing.readFrame(daemonIn) ?: break)
                    if (env.kind != Envelope.Kind.REQUEST) continue
                    val answer: MessageLite? = when (env.method) {
                        "Frame.Get" -> FrameInfo.getDefaultInstance()
                        "Frame.GetPreview" -> ImageRef.newBuilder().setPath(picture.path).build()
                        "Outlier.List" -> OutlierGroupList.newBuilder()
                            .addGroups(OutlierGroup.newBuilder().setId(1).setShouldRemove(RemoveReason.RR_USER_KEEP)).build()
                        else -> null
                    }
                    val out = Envelope.newBuilder().setId(env.id)
                    if (answer == null) out.setKind(Envelope.Kind.ERROR).setError("not under test").setErrorCode(425) // not made yet
                    else out.setKind(Envelope.Kind.RESPONSE).setPayload(ByteString.copyFrom(answer.toByteArray()))
                    synchronized(daemonToClientSink) { Framing.writeFrame(daemonToClientSink, out.build().toByteArray()) }
                }
            } catch (_: Throwable) {
                // pipe closed
            }
        }.apply { isDaemon = true; start() }
    }

    @AfterTest fun tearDown() {
        conn.close()
        scope.cancel()
        val _ = runCatching { clientToDaemonSink.close() }
        val _ = runCatching { daemonToClientSink.close() }
    }

    private val frames = FrameRepository { StarClient(conn) }
    private val outliers = OutlierRepository { StarClient(conn) }

    private fun sequence(cache: ImageCache = ImageCache()): SequenceViewModel {
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(100).setImageWidth(100).setImageHeight(100).build()
        return SequenceViewModel(
            scope, info, frames, ProcessingRepository(scope) { null }, outliers, cache, ExportRepository { null }, HorizonRepository { null },
        )
    }

    private suspend fun until(condition: () -> Boolean): Boolean =
        withTimeoutOrNull(3_000) { while (!condition()) delay(5); true } ?: false

    @Test fun releasingEmptiesTheListsAndLoadingAgainRestoresThem() = runBlocking {
        val vm = FrameViewModel(scope, "s", 0, outliers, frames)
        vm.load()?.join()
        assertEquals(listOf(1), vm.groups.value.map { it.id })

        vm.releaseLabels()
        assertTrue(vm.groups.value.isEmpty(), "the groups were kept")
        assertTrue(vm.decisions.value.isEmpty(), "the decisions were kept")

        vm.load()?.join()
        assertEquals(listOf(1), vm.groups.value.map { it.id })
        assertEquals(RemoveReason.RR_USER_KEEP, vm.decisions.value[1])
        assertTrue(failures.isEmpty(), "$failures")
    }

    @Test fun movingAwayKeepsOnlyTheFrameTheOutlierWindowLists() = runBlocking {
        val sequence = sequence()
        val listed = sequence.frameVMFor(0)
        val visited = sequence.frameVMFor(1)
        listed.load()?.join()
        visited.load()?.join()
        sequence.showInfoFor(listOf(1))

        sequence.setCurrentIndex(50)
        assertTrue(until { visited.groups.value.isEmpty() }, "a frame far behind kept its groups")
        assertEquals(listOf(1), listed.groups.value.map { it.id }, "the outlier window's frame lost its groups")
        assertEquals(RemoveReason.RR_USER_KEEP, listed.decisions.value[1])

        sequence.outlierWindowClosed()
        assertTrue(listed.groups.value.isEmpty(), "closing the window did not release its frame")
        assertTrue(failures.isEmpty(), "$failures")
    }

    /** What the app does on closing a sequence (see [closingASequenceClearsTheCache]), then a picture asked for too late. */
    @Test fun theCacheStaysEmptyAfterASequenceCloses() = runBlocking {
        val cache = ImageCache()
        val sequence = sequence(cache)
        assertNotNull(sequence.loadThumb(3))
        assertTrue(cache.cachedBytes > 0)

        sequence.close()
        cache.clear()
        assertNotNull(sequence.loadThumb(3))
        assertNull(cache.peek(picture.path), "a load of the closed sequence put its picture back")
        assertEquals(0L, cache.cachedBytes)
    }

    /** `AppViewModel` cannot be built in a test, so its wiring is read from the source. */
    @Test fun closingASequenceClearsTheCache() {
        val path = "src/main/kotlin/com/star/desktop/ui/app/AppViewModel.kt"
        val app = listOf(File(path), File("star-desktop/$path")).first { it.isFile }.readText()
        val teardown = app.substringAfter("private fun teardownSequence()").substringBefore("fun dismissError()")
        assertTrue("imageCache.clear()" in teardown, "closing a sequence keeps its pictures")
    }
}
