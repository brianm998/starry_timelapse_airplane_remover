package com.star.desktop.ui.sequence

import com.star.desktop.data.ExportRepository
import com.star.desktop.data.FrameRepository
import com.star.desktop.data.HorizonRepository
import com.star.desktop.data.ImageCache
import com.star.desktop.data.OutlierRepository
import com.star.desktop.data.ProcessingRepository
import com.star.desktop.domain.InteractionMode
import com.star.desktop.engine.StarClient
import com.star.desktop.engine.StdioConnection
import com.star.proto.SessionInfo
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** #1513: no start route runs while the painter holds an unsaved static horizon. */
class HorizonPainterProcessingGuardTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val toDaemon = PipedOutputStream()
    private val daemonIn = PipedInputStream(toDaemon, 1 shl 16)
    private val toClient = PipedOutputStream()
    private val clientIn = PipedInputStream(toClient, 1 shl 16)
    private val conn = StdioConnection(clientIn, toDaemon, scope)
    private val errors = CopyOnWriteArrayList<String>()

    @AfterTest fun tearDown() {
        conn.close(); scope.cancel()
        val _ = runCatching { toDaemon.close() }; val _ = runCatching { toClient.close() }
    }

    private fun vm(): SequenceViewModel {
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(5).setImageWidth(100).setImageHeight(100).build()
        return SequenceViewModel(
            scope, info, FrameRepository { StarClient(conn) }, ProcessingRepository(scope) { null },
            OutlierRepository { null }, ImageCache(), ExportRepository { null }, HorizonRepository { null },
            onError = { errors += it },
        )
    }

    @Test fun thePredicate() {
        assertTrue(horizonPainterBlocksProcessing(paintMode = true, startup = true, strokesStarted = false, tripodMoving = false))
        assertTrue(horizonPainterBlocksProcessing(paintMode = true, startup = false, strokesStarted = true, tripodMoving = false))
        assertFalse(horizonPainterBlocksProcessing(paintMode = true, startup = false, strokesStarted = true, tripodMoving = true))
        assertFalse(horizonPainterBlocksProcessing(paintMode = true, startup = false, strokesStarted = false, tripodMoving = false))
        assertFalse(horizonPainterBlocksProcessing(paintMode = false, startup = false, strokesStarted = false, tripodMoving = false))
    }

    @Test fun everyStartRouteIsRefusedWhileTheStartupPainterIsUp() {
        val v = vm()
        v.beginStartupHorizon(listOf(0))
        assertTrue(v.processingBlockedByHorizonPainter)
        val routes = listOf<() -> Unit>({ v.processAll() }, { v.processRemaining() }, { v.processCurrent() },
            { v.reprocessNext() }, { v.restartProcessing() })
        for (route in routes) route()
        assertEquals(routes.size, errors.size, "each route must say why it did nothing: $errors")
        assertEquals(0, v.processing.runsStarted)
    }

    @Test fun savedOrCancelledPainterAllowsProcessing() {
        val v = vm()
        v.beginStartupHorizon(listOf(0))
        v.endStartupHorizon()
        assertFalse(v.processingBlockedByHorizonPainter)
        v.findOutliersCurrent()
        assertTrue(errors.isEmpty(), "$errors")
    }

    @Test fun strokesOnAStaticSequenceBlock() {
        val v = vm()
        v.toggleHorizonPaint()
        assertFalse(v.processingBlockedByHorizonPainter)
        v.setHorizonPaintStarted(true)
        assertTrue(v.processingBlockedByHorizonPainter)
    }

    /** #4538: leaving edit mode closes the painter, so a frame change is not held back with no question shown. */
    @Test fun leavingEditModeClosesThePainterAndFramesMoveAgain() {
        for (mode in listOf(InteractionMode.SCRUB, InteractionMode.GRID)) {
            val v = vm()
            v.setMode(InteractionMode.EDIT)
            v.toggleHorizonPaint()
            v.setHorizonPaintStarted(true)
            v.setCurrentIndex(2)
            assertEquals(2, v.pendingHorizonFrameChange.value)
            v.setMode(mode)
            assertFalse(v.horizonPaintMode.value, "$mode")
            assertEquals(null, v.pendingHorizonFrameChange.value)
            v.setCurrentIndex(2)
            assertEquals(2, v.currentIndex.value, "$mode")
        }
    }

    @Test fun theStartupPainterStaysOpenThroughAModeChange() {
        val v = vm()
        v.beginStartupHorizon(listOf(0))
        v.setMode(InteractionMode.SCRUB)
        assertTrue(v.horizonPaintMode.value)
    }
}
