package com.star.desktop.ui.initial

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asSkiaBitmap
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.runComposeUiTest
import com.star.desktop.ui.dialogs.LocalWindowShowing
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertSame
import kotlin.test.assertTrue
import kotlinx.coroutines.awaitCancellation
import org.jetbrains.skia.ColorAlphaType
import org.jetbrains.skia.ColorType
import org.jetbrains.skia.ImageInfo

class IntroVideoBackgroundTest {
    private val info = ImageInfo(2, 2, ColorType.BGRA_8888, ColorAlphaType.OPAQUE)

    private fun newest(ring: IntroFrameRing): ImageBitmap? {
        var found: ImageBitmap? = null
        ring.withNewest { found = it }
        return found
    }

    @Test fun framesOlderThanTheKeptOnesAreClosedAndTheShownOneIsNot() {
        val ring = IntroFrameRing(keptOpen = 3)
        val pixels = ByteArray(16) { -1 }
        val shown = (1..5).map { ring.add(info, pixels) }
        // The displayed image is the bitmap itself, so closing it frees what was shown.
        assertEquals(listOf(true, true, false, false, false), shown.map { it.asSkiaBitmap().isClosed })
        assertSame(shown.last(), newest(ring))
        ring.closeOlder()
        assertEquals(listOf(true, true, true, true, false), shown.map { it.asSkiaBitmap().isClosed })
        assertSame(shown.last(), newest(ring))
    }

    @Test fun aFrameKeepsItsPixelsWhenTheBufferIsRefilled() {
        val ring = IntroFrameRing()
        val pixels = ByteArray(16) { -1 }
        val bitmap = ring.add(info, pixels).asSkiaBitmap()
        pixels.fill(0)
        assertTrue(bitmap.isImmutable)
        assertEquals(-1, bitmap.getColor(1, 1))
    }

    @OptIn(ExperimentalTestApi::class)
    @Test fun nothingPlaysWhileTheWindowIsHidden() = runComposeUiTest {
        var showing by mutableStateOf(false)
        var playing = false
        var starts = 0
        setContent {
            CompositionLocalProvider(LocalWindowShowing provides showing) {
                WhileWindowShowing("clip") {
                    starts++
                    playing = true
                    try {
                        awaitCancellation()
                    } finally {
                        playing = false
                    }
                }
            }
        }
        waitForIdle()
        assertEquals(0, starts)
        showing = true
        waitForIdle()
        assertTrue(playing)
        showing = false
        waitForIdle()
        assertFalse(playing)
        showing = true
        waitForIdle()
        assertTrue(playing)
        assertEquals(2, starts)
    }
}
