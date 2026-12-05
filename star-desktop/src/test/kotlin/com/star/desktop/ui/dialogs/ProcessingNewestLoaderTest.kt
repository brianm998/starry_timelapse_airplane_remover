package com.star.desktop.ui.dialogs

import androidx.compose.ui.graphics.ImageBitmap
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** The modal's newest-frame picture asks for the thumbnail size first and falls back to the full preview (ticket #1606). */
class ProcessingNewestLoaderTest {
    private val small = ImageBitmap(4, 3)
    private val full = ImageBitmap(40, 30)

    @Test fun thumbnailPreferred() = runTest {
        val asked = mutableListOf<Boolean>()
        val got = newestPictureLoader { _, thumb -> asked += thumb; if (thumb) small else full }(7)
        assertEquals(small, got)
        assertEquals(listOf(true), asked)
    }

    @Test fun fallsBackToPreview() = runTest {
        val asked = mutableListOf<Boolean>()
        val got = newestPictureLoader { _, thumb -> asked += thumb; if (thumb) null else full }(7)
        assertEquals(full, got)
        assertEquals(listOf(true, false), asked)
    }

    @Test fun neitherIsNull() = runTest {
        assertNull(newestPictureLoader { _, _ -> null }(7))
    }

    @Test fun bigPreviewIsDecodedToTheBox() = runTest {
        val got = newestPictureLoader { _, _ -> ImageBitmap(1617, 1080) }(7)!!
        assertEquals(true, got.width <= 192 && got.height <= 128)
        assertEquals("${got.width}x${got.height}", ProcessingThumbnailDebug.lastSize)
    }
}
