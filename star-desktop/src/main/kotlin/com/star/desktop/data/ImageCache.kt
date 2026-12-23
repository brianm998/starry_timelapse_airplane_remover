package com.star.desktop.data

import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asComposeImageBitmap
import androidx.compose.ui.graphics.asSkiaBitmap
import androidx.compose.ui.graphics.toComposeImageBitmap
import com.star.desktop.util.Log
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.jetbrains.skia.Bitmap
import org.jetbrains.skia.Codec
import org.jetbrains.skia.ColorAlphaType
import org.jetbrains.skia.ColorSpace
import org.jetbrains.skia.ColorType
import org.jetbrains.skia.Data
import org.jetbrains.skia.EncodedImageFormat
import org.jetbrains.skia.ImageInfo
import java.io.File
import java.util.LinkedHashMap
import java.util.concurrent.atomic.AtomicLong
import javax.imageio.ImageIO

/**
 * Loads 8-bit display images (JPEG/PNG previews produced by `stard`) into Compose [ImageBitmap]s,
 * with an LRU cache bounded to [maxBytes] of bitmap data (width x height x 4 bytes each), so a 1617 x 1080 preview weighs what
 * it costs and 80 x 60 thumbnails cannot push it out. One image larger than the budget is still kept, alone. The client only
 * ever loads paths `stard` hands back via `ImageRef` — it never computes a StarCore path itself.
 */
class ImageCache internal constructor(
    private val maxBytes: Long,
    private val reader: (String) -> ImageBitmap?,
) {
    constructor(maxBytes: Long = DEFAULT_MAX_BYTES) : this(maxBytes, { path -> loadFromDisk(path) })


    /** Access-ordered, so the eldest entry is the least recently used. Every access holds the map's own lock. */
    private val cache = LinkedHashMap<String, ImageBitmap>(64, 0.75f, true)
    private var totalBytes = 0L

    /** Bumped by [clear], and per path by an invalidate, so a load that was reading meanwhile does not cache its stale bitmap. Under the cache lock. */
    private var epoch = 0L
    private val generations = HashMap<String, Long>()

    /** How many times the cache has been [clear]ed: a [load] given an earlier value does not keep what it reads. */
    val clearCount: Long get() = synchronized(cache) { epoch }

    /** Held while a full-size picture is decoded: see [loadUncached]. */
    private val fullSizeDecode = Mutex()

    /** Bytes of bitmap data currently cached. */
    val cachedBytes: Long get() = synchronized(cache) { totalBytes }

    /** Which cached paths show which frame, so a frame's pictures can be dropped without knowing their paths. */
    private val pathsByFrame = java.util.concurrent.ConcurrentHashMap<Int, MutableSet<String>>()

    fun peek(path: String): ImageBitmap? = synchronized(cache) { cache[path] }

    /**
     * Load [path], remembering (when [frameIndex] is given) that it is a picture of that frame. [since] is the [clearCount] its
     * caller started under: a session's loads pass it, so one that gets here after the session closed caches nothing.
     */
    suspend fun load(path: String, frameIndex: Int? = null, since: Long? = null): ImageBitmap? = withContext(Dispatchers.IO) {
        // Tracked before the read, so an invalidateFrame that arrives while the read is running finds this path and bumps its generation.
        if (frameIndex != null) track(frameIndex, path)
        synchronized(cache) { cache[path] } ?: run {
            val (startEpoch, startGeneration) = synchronized(cache) { epoch to (generations[path] ?: 0L) }
            reader(path)?.also { put(path, frameIndex, since ?: startEpoch, startGeneration, it) }
        }
    }

    /**
     * Read the image at [path] without keeping it: for the one full-size bitmap the view holds while zoomed in, which is far too
     * large to sit among the cache's previews. One is decoded at a time: a decode cannot be interrupted and holds several hundred
     * MB while it runs, so stepping through frames zoomed in must not stack them up. A caller cancelled while waiting reads nothing.
     */
    suspend fun loadUncached(path: String): ImageBitmap? = withContext(Dispatchers.IO) {
        fullSizeDecode.withLock {
            ensureActive()
            reader(path)
        }
    }

    /** `stard` rewrites a frame's images in place, so a path's old bitmap is wrong once the frame is saved. */
    fun invalidate(path: String) = synchronized(cache) {
        generations[path] = (generations[path] ?: 0L) + 1
        remove(path)
    }

    /** Drop every picture of frame [frameIndex] that was loaded with it. */
    fun invalidateFrame(frameIndex: Int) {
        synchronized(cache) {
            pathsByFrame.remove(frameIndex)?.let { paths ->
                paths.forEach {
                    generations[it] = (generations[it] ?: 0L) + 1
                    remove(it)
                }
            }
        }
    }

    fun clear() {
        synchronized(cache) {
            epoch++
            cache.clear()
            totalBytes = 0
            pathsByFrame.clear()
        }
    }

    private fun track(frameIndex: Int, path: String) {
        pathsByFrame.computeIfAbsent(frameIndex) { java.util.concurrent.ConcurrentHashMap.newKeySet() }.add(path)
    }

    private fun bytesOf(bitmap: ImageBitmap) = bitmap.width.toLong() * bitmap.height * 4

    /** Caller holds the lock. */
    private fun remove(path: String) {
        cache.remove(path)?.let { totalBytes -= bytesOf(it) }
    }

    /** Insert [bitmap], then drop least-recently-used entries until the budget holds, never the one just inserted. */
    private fun put(path: String, frameIndex: Int?, startEpoch: Long, startGeneration: Long, bitmap: ImageBitmap) = synchronized(cache) {
        if (epoch != startEpoch || (generations[path] ?: 0L) != startGeneration) return@synchronized
        if (frameIndex != null) track(frameIndex, path)
        remove(path)
        cache[path] = bitmap
        totalBytes += bytesOf(bitmap)
        val oldestFirst = cache.entries.iterator()
        while (totalBytes > maxBytes && oldestFirst.hasNext()) {
            val eldest = oldestFirst.next()
            if (eldest.key == path) break
            totalBytes -= bytesOf(eldest.value)
            oldestFirst.remove()
        }
    }

    companion object {
        internal fun loadFromDisk(path: String): ImageBitmap? {
            val file = File(path)
            if (!file.exists()) {
                Log.w("ImageCache") { "file not found: $path" }
                return null
            }
            return try {
                decodeWithCodec(file.readBytes())
                    ?: ImageIO.read(file)?.toComposeImageBitmap()?.also { it.asSkiaBitmap().setImmutable() }
                    ?: run { Log.w("ImageCache") { "unreadable image: $path" }; null }
            } catch (e: Exception) {
                Log.e("ImageCache", e) { "failed to read $path" }
                null
            }
        }

        /**
         * [bytes], an 8-bit JPEG or PNG, decoded by Skia straight into an immutable bitmap (a mutable one is copied whole on every
         * draw). Null for anything else, and for what Skia would show in other colours than ImageIO does: the caller reads that with
         * ImageIO. Those are grey pictures (ImageIO takes their values as linear light) and 16-bit PNGs.
         */
        internal fun decodeWithCodec(bytes: ByteArray): ImageBitmap? = try {
            Data.makeFromBytes(bytes).use { data ->
                Codec.makeFromData(data).use { codec -> decode(codec, bytes) }
            }
        } catch (e: Exception) {
            Log.d("ImageCache") { "left to ImageIO: ${e.message}" }
            null
        }

        private fun decode(codec: Codec, bytes: ByteArray): ImageBitmap? {
            // An embedded profile is applied to a JPEG and ignored in a PNG, as ImageIO does. No colour space means no conversion.
            val colorSpace = when (codec.encodedImageFormat) {
                EncodedImageFormat.JPEG -> {
                    if (codec.imageInfo.colorType == ColorType.GRAY_8) return null
                    ColorSpace.sRGB
                }
                EncodedImageFormat.PNG -> {
                    // IHDR's bit depth and colour type; 0 and 4 are grey, without and with alpha.
                    val depth = bytes[24].toInt()
                    val colorType = bytes[25].toInt()
                    if (depth > 8 || colorType == 0 || colorType == 4) return null
                    null
                }
                else -> return null
            }
            val alpha = if (codec.imageInfo.colorAlphaType == ColorAlphaType.OPAQUE) ColorAlphaType.OPAQUE else ColorAlphaType.UNPREMUL
            val bitmap = Bitmap()
            bitmap.allocPixels(ImageInfo(codec.width, codec.height, ColorType.N32, alpha, colorSpace))
            codec.readPixels(bitmap)
            bitmap.setImmutable()
            collectIfDue(codec.width.toLong() * codec.height * 4)
            return bitmap.asComposeImageBitmap()
        }

        /**
         * A bitmap's pixels are native memory, freed only once the garbage collector finds its tiny Java wrapper dead, and decoding
         * into them puts too little on the Java heap to make it look. So it is asked to after every [COLLECT_AFTER_BYTES] decoded.
         */
        private fun collectIfDue(bytes: Long) {
            if (decodedSinceCollect.addAndGet(bytes) < COLLECT_AFTER_BYTES) return
            decodedSinceCollect.set(0)
            System.gc()
        }

        private val decodedSinceCollect = AtomicLong()
        private const val COLLECT_AFTER_BYTES = 1024L * 1024 * 1024

        /** About 36 full-size previews. */
        const val DEFAULT_MAX_BYTES = 256L * 1024 * 1024
    }
}
