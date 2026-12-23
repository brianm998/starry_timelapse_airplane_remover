package com.star.desktop.data

import androidx.compose.ui.graphics.toPixelMap
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import java.awt.image.BufferedImage
import java.io.File
import javax.imageio.ImageIO
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNotSame
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

/** `stard` rewrites a frame's previews in place; the cache has to be able to forget them by frame. */
class ImageCacheTest {
    private fun png(name: String, shade: Int): File {
        val f = File.createTempFile(name, ".png")
        f.deleteOnExit()
        val img = BufferedImage(4, 4, BufferedImage.TYPE_INT_RGB)
        for (x in 0 until 4) for (y in 0 until 4) img.setRGB(x, y, shade * 0x010101)
        ImageIO.write(img, "png", f)
        return f
    }

    private fun sized(name: String, width: Int, height: Int): File {
        val f = File.createTempFile(name, ".png")
        f.deleteOnExit()
        ImageIO.write(BufferedImage(width, height, BufferedImage.TYPE_INT_RGB), "png", f)
        return f
    }

    @Test
    fun aCachedPictureIsServedWithoutReadingTheFileAgain() = runBlocking {
        val cache = ImageCache()
        val f = png("cached", 10)
        val first = cache.load(f.path, 3)
        f.delete()
        assertSame(first, cache.load(f.path, 3))
    }

    @Test
    fun invalidatingAFrameDropsEveryPictureLoadedForIt() = runBlocking {
        val cache = ImageCache()
        val a = png("first", 10)
        val b = png("second", 20)
        val other = png("other", 30)
        cache.load(a.path, 3)
        cache.load(b.path, 3)
        val kept = cache.load(other.path, 4)

        cache.invalidateFrame(3)

        assertNull(cache.peek(a.path), "frame 3's first picture survived invalidation")
        assertNull(cache.peek(b.path), "frame 3's second picture survived invalidation")
        assertSame(kept, cache.peek(other.path), "another frame's picture was dropped")
    }

    @Test
    fun aPictureRewrittenInPlaceIsReadAgainAfterInvalidation() = runBlocking {
        val cache = ImageCache()
        val f = png("rewritten", 10)
        val before = cache.load(f.path, 1)
        ImageIO.write(BufferedImage(8, 8, BufferedImage.TYPE_INT_RGB), "png", f)

        cache.invalidateFrame(1)
        val after = cache.load(f.path, 1)

        assertNotNull(after)
        assertNotSame(before, after)
    }

    @Test
    fun picturesLoadedWithoutAFrameAreOnlyDroppedByPath() = runBlocking {
        val cache = ImageCache()
        val f = png("nameless", 10)
        val bmp = cache.load(f.path)
        cache.invalidateFrame(0)
        assertSame(bmp, cache.peek(f.path))
        cache.invalidate(f.path)
        assertNull(cache.peek(f.path))
    }

    @Test
    fun largeImagesAreEvictedByBytes() = runBlocking {
        val each = 100L * 100 * 4
        val budget = 3 * each
        val cache = ImageCache(maxBytes = budget)
        val files = (0 until 6).map { sized("large$it", 100, 100) }
        for (f in files) {
            cache.load(f.path)
            assertTrue(cache.cachedBytes <= budget, "cache holds ${cache.cachedBytes} bytes, budget is $budget")
        }
        assertEquals(3 * each, cache.cachedBytes)
        assertNull(cache.peek(files[0].path), "the least recently used picture was kept")
        assertNotNull(cache.peek(files[5].path), "the newest picture was dropped")

        // a single image larger than the budget is still kept, alone
        val huge = sized("huge", 200, 200)
        cache.load(huge.path)
        assertNotNull(cache.peek(huge.path))
        assertEquals(200L * 200 * 4, cache.cachedBytes)
        assertNull(cache.peek(files[5].path))
    }

    @Test
    fun manySmallImagesDoNotEvictALargeOne() = runBlocking {
        val cache = ImageCache()
        val preview = sized("preview", 1617, 1080)
        val bmp = cache.load(preview.path)
        val thumb = sized("thumb", 80, 60)
        for (i in 0 until 200) {
            // distinct paths with the same pixels
            val copy = File.createTempFile("thumb$i", ".png").also { it.deleteOnExit() }
            thumb.copyTo(copy, overwrite = true)
            cache.load(copy.path)
        }
        assertSame(bmp, cache.peek(preview.path), "200 thumbnails evicted the preview")
    }

    private fun picture(format: String, width: Int, height: Int): File {
        val f = File.createTempFile("scaled", ".$format")
        f.deleteOnExit()
        val img = BufferedImage(width, height, BufferedImage.TYPE_INT_RGB)
        img.createGraphics().apply { color = java.awt.Color(200, 100, 40); fillRect(0, 0, width, height); dispose() }
        ImageIO.write(img, format, f)
        return f
    }

    @Test
    fun aSmallTargetGivesABitmapOfTheNextSizeStepCountedAtItsRealBytes() = runBlocking {
        for (format in listOf("jpg", "png")) {
            val cache = ImageCache()
            val f = picture(format, 1617, 1080)
            val small = assertNotNull(cache.load(f.path, 1, width = 100))
            assertEquals(160, small.width, format)
            assertEquals(106, small.height, format)
            assertEquals(160L * 106 * 4, cache.cachedBytes, format)
            assertSame(small, cache.load(f.path, 1, width = 150), "$format: the same step was decoded again")

            // The colours are the full decode's (JPEG rounding aside).
            val full = assertNotNull(cache.load(f.path, 1))
            assertEquals(1617, full.width, format)
            val expected = full.toPixelMap()[800, 500]
            val actual = small.toPixelMap()[80, 50]
            assertEquals(expected.red, actual.red, 0.02f, format)
            assertEquals(expected.green, actual.green, 0.02f, format)
            assertEquals(expected.blue, actual.blue, 0.02f, format)
        }
    }

    @Test
    fun aPictureSmallerThanTheTargetIsNotEnlarged() = runBlocking {
        val cache = ImageCache()
        assertEquals(80, assertNotNull(cache.load(picture("jpg", 80, 60).path, width = 600)).width)
    }

    @Test
    fun invalidatingAPathDropsAllItsSizes() = runBlocking {
        val cache = ImageCache()
        val f = picture("jpg", 1617, 1080)
        val widths = listOf(100, 300, 600, 1200, ImageCache.FULL_SIZE)
        for (drop in listOf<() -> Unit>({ cache.invalidate(f.path) }, { cache.invalidateFrame(2) })) {
            widths.forEach { cache.load(f.path, 2, it) }
            widths.forEach { assertNotNull(cache.peek(f.path, it)) }
            drop()
            widths.forEach { assertNull(cache.peek(f.path, it), "width $it survived invalidation") }
            assertEquals(0L, cache.cachedBytes)
        }
    }

    @Test
    fun byteTotalFollowsInvalidation() = runBlocking {
        val cache = ImageCache()
        val a = sized("tiny-a", 10, 10)
        val b = sized("tiny-b", 20, 10)
        val c = sized("tiny-c", 30, 10)
        cache.load(a.path, 1)
        cache.load(b.path, 1)
        cache.load(c.path, 2)
        assertEquals((100 + 200 + 300) * 4L, cache.cachedBytes)

        cache.invalidate(c.path)
        assertEquals((100 + 200) * 4L, cache.cachedBytes)

        cache.invalidateFrame(1)
        assertEquals(0L, cache.cachedBytes)

        cache.load(a.path)
        cache.load(b.path)
        cache.clear()
        assertEquals(0L, cache.cachedBytes)

        // invalidating something not cached changes nothing
        cache.load(a.path)
        cache.invalidate(b.path)
        assertEquals(100 * 4L, cache.cachedBytes)
    }
}

class ImageCacheRaceTest {
    private fun bitmap() = androidx.compose.ui.graphics.ImageBitmap(2, 2)

    /** Runs a load that blocks in the reader, applies [during], releases it, and returns the cache, reader-call count and path. */
    private fun raced(during: (ImageCache) -> Unit): Triple<ImageCache, java.util.concurrent.atomic.AtomicInteger, String> {
        val entered = java.util.concurrent.CountDownLatch(1)
        val release = java.util.concurrent.CountDownLatch(1)
        val calls = java.util.concurrent.atomic.AtomicInteger()
        val cache = ImageCache(ImageCache.DEFAULT_MAX_BYTES) { _, _ ->
            if (calls.incrementAndGet() == 1) { entered.countDown(); release.await() }
            bitmap()
        }
        val job = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.Dispatchers.IO).let { sc ->
            sc.async { cache.load("p", 7) }
        }
        entered.await()
        during(cache)
        release.countDown()
        runBlocking { job.await() }
        return Triple(cache, calls, "p")
    }

    private fun check(during: (ImageCache) -> Unit) {
        val (cache, calls, path) = raced(during)
        assertNull(cache.peek(path))
        runBlocking { cache.load(path, 7) }
        assertEquals(2, calls.get())
    }

    @Test fun anInvalidateDuringALoadIsNotUndoneByIt() {
        check { it.invalidateFrame(7) }
        check { it.invalidate("p") }
    }

    @Test fun aClearDuringALoadIsNotUndoneByIt() = check { it.clear() }
}
