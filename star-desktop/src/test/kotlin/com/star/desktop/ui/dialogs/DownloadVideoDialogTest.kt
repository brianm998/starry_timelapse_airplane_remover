package com.star.desktop.ui.dialogs

import com.star.desktop.domain.DownloadVideoModel
import com.star.proto.DownloadProgressBytes
import com.star.proto.DownloadVideoProgress
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** The "Load Video from URL…" dialog's rules with a fake `Session.DownloadVideo` flow, as the macOS `DownloadVideoSheetTests` has them. */
class DownloadVideoDialogTest {
    private fun progress(received: Long, total: Long) = DownloadVideoProgress.newBuilder()
        .setProgress(DownloadProgressBytes.newBuilder().setReceived(received).setTotal(total).setTotalKnown(true)).build()
    private fun done(path: String) = DownloadVideoProgress.newBuilder().setDone(path).build()
    private fun refused(message: String) = DownloadVideoProgress.newBuilder().setRefused(message).build()

    private fun model(
        folder: String = "/tmp/videos",
        onDone: (String) -> Unit = {},
        downloader: (String, String) -> Flow<DownloadVideoProgress>,
    ) = DownloadVideoModel(CoroutineScope(Dispatchers.Unconfined), folder, downloader, onDone)

    @Test fun downloadIsDisabledUntilThereIsALinkAndAFolder() {
        val m = model(folder = "") { _, _ -> flowOf() }
        assertFalse(m.canDownload())
        m.setUrl("https://example.com/sky.mp4")
        assertFalse(m.canDownload(), "no folder")
        m.setFolder("/tmp/videos")
        assertTrue(m.canDownload())
        m.setUrl("sky.mp4")
        assertFalse(m.canDownload(), "not a link")
        m.setUrl("HTTPS://example.com/sky.mp4")
        assertTrue(m.canDownload())
    }

    @Test fun progressThenDoneHandsTheVideoToTheImportFlow() {
        var handed: String? = null
        val m = model(onDone = { handed = it }) { _, _ -> flow { emit(progress(10, 100)); emit(progress(100, 100)); emit(done("/tmp/videos/sky.mp4")) } }
        m.setUrl("https://example.com/sky.mp4")
        m.start()
        assertEquals("/tmp/videos/sky.mp4", handed)
        assertEquals(100L, m.received.value)
        assertEquals(100L, m.total.value)
        assertFalse(m.downloading.value)
        assertNull(m.error.value)
    }

    @Test fun aRefusalShowsInlineAndKeepsTheDialogOpen() {
        var handed: String? = null
        val m = model(onDone = { handed = it }) { _, _ -> flowOf(refused("YouTube videos can't be downloaded.")) }
        m.setUrl("https://youtu.be/abc")
        m.start()
        assertEquals("YouTube videos can't be downloaded.", m.error.value)
        assertNull(handed)
        assertFalse(m.downloading.value)
        assertTrue(m.canDownload(), "the link can be fixed and tried again")
    }

    @Test fun cancelCancelsTheJob() = runBlocking {
        val started = CompletableDeferred<Unit>()
        val cancelled = CompletableDeferred<Unit>()
        val m = model { _, _ ->
            flow {
                started.complete(Unit)
                try { awaitCancellation() } finally { cancelled.complete(Unit) }
            }
        }
        m.setUrl("https://example.com/sky.mp4")
        m.start()
        started.await()
        assertTrue(m.downloading.value)
        m.cancel()
        cancelled.await()
        assertTrue(assertNotNull(m.job).isCancelled)
        assertFalse(m.downloading.value)
        assertNull(m.error.value)
    }
}
