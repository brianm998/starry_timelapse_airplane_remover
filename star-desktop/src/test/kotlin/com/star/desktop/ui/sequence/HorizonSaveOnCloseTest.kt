package com.star.desktop.ui.sequence

import com.google.protobuf.ByteString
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
import com.star.proto.SessionInfo
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

/** The painter closed with H or the panel button: a save the daemon refuses is reported, not only logged. */
class HorizonSaveOnCloseTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val toDaemon = PipedOutputStream()
    private val daemonIn = PipedInputStream(toDaemon, 1 shl 16)
    private val toClient = PipedOutputStream()
    private val clientIn = PipedInputStream(toClient, 1 shl 16)
    private val conn = StdioConnection(clientIn, toDaemon, scope)
    private val errors = LinkedBlockingQueue<String>()

    @AfterTest fun tearDown() {
        conn.close(); scope.cancel()
        val _ = runCatching { toDaemon.close() }; val _ = runCatching { toClient.close() }
    }

    @Test fun aFailedSaveOnCloseIsReported() {
        val reason = "Could not save the horizon to /read-only/reference.tiff."
        conn.start()
        thread(isDaemon = true) {
            val _ = runCatching {
                while (true) {
                    val env = Envelope.parseFrom(Framing.readFrame(daemonIn) ?: break)
                    val reply = Envelope.newBuilder().setId(env.id).setKind(Envelope.Kind.ERROR)
                        .setErrorCode(500).setError(reason).setPayload(ByteString.EMPTY).build()
                    Framing.writeFrame(toClient, reply.toByteArray())
                }
            }
        }
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(5).setImageWidth(100).setImageHeight(100).build()
        val vm = SequenceViewModel(
            scope, info, FrameRepository { StarClient(conn) }, ProcessingRepository(scope) { null },
            OutlierRepository { null }, ImageCache(), ExportRepository { null }, HorizonRepository { StarClient(conn) },
            onError = { errors += it },
        )

        vm.saveHorizonReferenceInBackground(0, List(100) { 50 }, 100, 100)

        val message = assertNotNull(errors.poll(10, TimeUnit.SECONDS), "nothing was reported")
        assertTrue(reason in message, message)
    }
}
