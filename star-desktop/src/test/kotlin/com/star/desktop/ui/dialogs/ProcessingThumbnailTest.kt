package com.star.desktop.ui.dialogs

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.runComposeUiTest
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.star.desktop.i18n.Strings
import com.star.desktop.i18n.localized
import com.star.desktop.ui.theme.StarTheme
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.test.performClick
import org.jetbrains.skia.EncodedImageFormat
import org.jetbrains.skia.Surface

/** The processing modal's thumbnail swaps only once the new picture is loaded, and keeps its place whatever the status beside it says. */
@OptIn(ExperimentalTestApi::class, ExperimentalCoroutinesApi::class)
class ProcessingThumbnailTest {
    @AfterTest fun systemLanguage() = Strings.setOverride(null)

    /** Loads that finish when the test says so. */
    private class Loads {
        val asked = ArrayList<Int>()
        private val waiting = HashMap<Int, CompletableDeferred<String?>>()
        suspend fun load(index: Int): String? {
            asked += index
            return CompletableDeferred<String?>().also { waiting[index] = it }.await()
        }
        fun finish(index: Int, picture: String?) = waiting.remove(index)!!.complete(picture)
    }

    /** A2 */
    @Test fun theOldPictureStaysUntilTheNewOneIsLoaded() = runTest {
        val loads = Loads()
        val swap = ThumbnailSwap(minSwapMillis = 0, retryMillis = 0, load = loads::load)
        val wanted = MutableStateFlow<Int?>(null)
        val job = launch { swap.follow(wanted) }
        runCurrent()
        assertNull(swap.shown)

        wanted.value = 1; runCurrent()
        loads.finish(1, "one"); runCurrent()
        assertEquals("one", swap.shown)

        wanted.value = 2; runCurrent()
        assertEquals("one", swap.shown, "still loading the new picture")
        // Newer frames arriving during a load do not cut it short; the newest is loaded next.
        wanted.value = 3; runCurrent()
        wanted.value = 4; runCurrent()
        loads.finish(2, "two"); runCurrent()
        assertEquals("two", swap.shown)
        loads.finish(4, "four"); runCurrent()
        assertEquals("four", swap.shown)
        assertEquals(listOf(1, 2, 4), loads.asked)

        // No complete frame for a moment, then one that will not load: the picture stays.
        wanted.value = null; runCurrent()
        assertEquals("four", swap.shown)
        wanted.value = 5; runCurrent()
        repeat(ThumbnailSwap.ATTEMPTS) { loads.finish(5, null); runCurrent() }
        assertEquals("four", swap.shown)
        job.cancel()
    }

    /** A1 */
    @Test fun theThumbnailDoesNotMoveWithTheLimitedByText() {
        for (language in listOf("en", "de")) {
            Strings.setOverride(language)
            runComposeUiTest {
                var status by mutableStateOf<String?>(null)
                setContent {
                    StarTheme {
                        // Layout only: Reduce Motion keeps the gear's endless tick out, which waitForIdle() cannot wait out.
                        CompositionLocalProvider(com.star.desktop.ui.components.LocalReduceMotion provides true) {
                            Box(Modifier.size(600.dp, 600.dp), contentAlignment = Alignment.Center) {
                                ProcessingHeader(
                                    frameStatus = "", overall = null, headline = null,
                                    thumbnail = { ProcessingThumbnailBox(null) },
                                    resources = { ResourceProfileContent("full", status, stacked = false, statusWidth = rememberResourceStatusWidth()) {} },
                                )
                            }
                        }
                    }
                }
                waitForIdle()
                val first = onNodeWithTag("processing.thumbnail").getUnclippedBoundsInRoot()
                for (next in resourceStatusCandidates() + localized("ui.use_status_limited", "disk /Volumes/sp") + localized("ui.use_status_limited", "disk /Volumes/A rather long name for an external backup volume")) {
                    status = next
                    waitForIdle()
                    val bounds = onNodeWithTag("processing.thumbnail").getUnclippedBoundsInRoot()
                    assertEquals(first.left, bounds.left, "$language: $next")
                    assertEquals(first.top, bounds.top, "$language: $next")
                }
            }
        }
    }

    private fun frames(range: IntRange) = range.toList()

    private suspend fun <T : Any> Flipbook<T>.loadAll() {
        repeat(1000) { if (!loadNext()) return }
        error("still loading")
    }

    @Test fun theFlipbookPlaysInOrderWrappingAndKeepsItsPlaceAsItGrows() = runTest {
        val asked = ArrayList<Int>()
        val book = Flipbook { asked += it; "p$it" }
        book.setSegment(frames(5..7))
        book.loadNext()
        assertNull(book.shown, "one picture is no loop")
        book.loadAll()
        assertEquals("p5", book.shown)
        book.advance()
        assertEquals("p6", book.shown)
        // Grows at both ends.
        book.setSegment(frames(4..8))
        assertEquals("p6", book.shown)
        book.loadAll()
        assertEquals(listOf(5, 6, 7, 4, 8), asked, "only the new ones are loaded")
        for (expected in listOf("p7", "p8", "p4", "p5")) {
            book.advance()
            assertEquals(expected, book.shown)
        }
    }

    @Test fun theFlipbookDropsWhatLeftTheRunAndHoldsNoMoreThanItsCapacity() = runTest {
        val book = Flipbook { "p$it" }
        book.setSegment(frames(0..129))
        book.loadAll()
        assertEquals(120, book.loadedCount)
        assertEquals("p10", book.shown)
        book.setSegment(frames(11..130))
        assertEquals(119, book.loadedCount)
        assertEquals("p11", book.shown, "the one shown left")
        book.loadAll()
        assertEquals(120, book.loadedCount)
        book.setSegment(emptyList())
        assertEquals(0, book.loadedCount)
        assertNull(book.shown)
    }

    @Test fun aFailedFlipbookLoadIsRetriedAfterTheOthersAndGivenUp() = runTest {
        val asked = ArrayList<Int>()
        val book = Flipbook<String>(retryMillis = 1000, now = { testScheduler.currentTime }) { asked += it; if (it == 1) null else "p$it" }
        book.setSegment(frames(1..3))
        book.loadAll()
        assertEquals(listOf(1, 2, 3), asked, "not retried before it is due")
        asked.clear()
        repeat(10) {
            testScheduler.advanceTimeBy(1000)
            book.loadNext()
        }
        assertEquals(List(Flipbook.ATTEMPTS - 1) { 1 }, asked)
    }

    @Test fun theFlipbookLoadsThrottledAndStopsWhenCancelled() = runTest {
        val asked = ArrayList<Long>()
        val book = Flipbook(now = { testScheduler.currentTime }) { asked += testScheduler.currentTime; "p$it" }
        book.setSegment(frames(0..99))
        book.run(playing = false)
        assertEquals(0, asked.size)

        val job = launch { book.run(playing = true) }
        testScheduler.advanceTimeBy(1001)
        assertEquals(listOf(0L, 250L, 500L, 750L, 1000L), asked)
        val before = book.shown
        testScheduler.advanceTimeBy(1000L / FLIPBOOK_FRAMES_PER_SECOND)
        testScheduler.runCurrent()
        assertNotEquals(before, book.shown, "playing")
        job.cancel()
        val count = asked.size
        val shown = book.shown
        testScheduler.advanceTimeBy(5000)
        assertEquals(count, asked.size)
        assertEquals(shown, book.shown)
    }

    @Test fun aClickTogglesAndNothingLoadsWhileHiddenOrGone() = runComposeUiTest {
        var showing by mutableStateOf(true)
        var present by mutableStateOf(true)
        var flipbook by mutableStateOf(true)
        var toggles = 0
        var small = 0
        val loadNewest: suspend (Int) -> ImageBitmap? = { ImageBitmap(2, 2) }
        val loadSmall: suspend (Int) -> ImageBitmap? = { small++; ImageBitmap(2, 2) }
        mainClock.autoAdvance = false
        setContent {
            StarTheme {
                CompositionLocalProvider(LocalWindowShowing provides showing) {
                    if (present) ProcessingFrameThumbnail(
                        newest = 99, run = (0..99).toList(), showsFlipbookWanted = flipbook,
                        onToggle = { toggles++; flipbook = !flipbook }, loadNewest = loadNewest, loadSmall = loadSmall,
                    )
                }
            }
        }
        fun pass(millis: Long = 1000) {
            mainClock.advanceTimeBy(millis)
            waitForIdle()
        }
        pass()
        assertTrue(small > 0)
        onNodeWithTag("processing.thumbnail").performClick()
        pass(100)
        assertEquals(1, toggles)
        var count = small
        pass()
        assertEquals(count, small, "switched off")
        onNodeWithTag("processing.thumbnail").performClick()
        pass()
        assertEquals(2, toggles)
        assertTrue(small > count)

        showing = false
        pass(100)
        count = small
        pass()
        assertEquals(count, small, "hidden")
        showing = true
        pass()
        assertTrue(small > count)

        present = false
        pass(100)
        count = small
        pass()
        assertEquals(count, small, "gone")
    }

    @Test fun reduceMotionNeverStartsTheFlipbookAndOtherwiseItPlays() {
        fun smallLoads(reduce: Boolean): Int {
          var small = 0
          runComposeUiTest {
            mainClock.autoAdvance = false
            setContent {
                StarTheme {
                    CompositionLocalProvider(com.star.desktop.ui.components.LocalReduceMotion provides reduce) {
                        ProcessingFrameThumbnail(
                            newest = 9, run = (0..9).toList(), showsFlipbookWanted = true, onToggle = {},
                            loadNewest = { ImageBitmap(2, 2) }, loadSmall = { small++; ImageBitmap(2, 2) },
                        )
                    }
                }
            }
            mainClock.advanceTimeBy(2000)
            waitForIdle()
          }
          return small
        }
        assertEquals(0, smallLoads(true))
        assertTrue(smallLoads(false) > 0)
    }

    @Test fun aFlipbookPictureIsDecodedToThumbnailSize() {
        fun encoded(width: Int, height: Int, format: EncodedImageFormat): ByteArray {
            val surface = Surface.makeRasterN32Premul(width, height)
            return surface.makeImageSnapshot().encodeToData(format, 80)!!.bytes
        }
        for (format in listOf(EncodedImageFormat.JPEG, EncodedImageFormat.PNG)) {
            for ((width, height) in listOf(1617 to 1080, 1920 to 1080, 800 to 1200)) {
                val picture = decodeFlipbookPicture(encoded(width, height, format))!!
                assertTrue(picture.width <= 192 && picture.height <= 128, "$format $width x $height: ${picture.width} x ${picture.height}")
                assertTrue(picture.width >= 191 || picture.height >= 127, "$format $width x $height: ${picture.width} x ${picture.height}")
            }
            // Never made larger.
            assertEquals(40, decodeFlipbookPicture(encoded(40, 30, format))!!.width)
        }
        assertNull(decodeFlipbookPicture(byteArrayOf(1, 2, 3)))
    }
}
