package com.star.desktop.data

import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.toComposeImageBitmap
import com.star.desktop.util.Log
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.util.LinkedHashMap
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

    /** Bytes of bitmap data currently cached. */
    val cachedBytes: Long get() = synchronized(cache) { totalBytes }

    /** Which cached paths show which frame, so a frame's pictures can be dropped without knowing their paths. */
    private val pathsByFrame = java.util.concurrent.ConcurrentHashMap<Int, MutableSet<String>>()

    fun peek(path: String): ImageBitmap? = synchronized(cache) { cache[path] }

    /** Load [path], remembering (when [frameIndex] is given) that it is a picture of that frame. */
    suspend fun load(path: String, frameIndex: Int? = null): ImageBitmap? = withContext(Dispatchers.IO) {
        // Tracked before the read, so an invalidateFrame that arrives while the read is running finds this path and bumps its generation.
        if (frameIndex != null) track(frameIndex, path)
        synchronized(cache) { cache[path] } ?: run {
            val (startEpoch, startGeneration) = synchronized(cache) { epoch to (generations[path] ?: 0L) }
            reader(path)?.also { put(path, frameIndex, startEpoch, startGeneration, it) }
        }
    }

    /**
     * Read the image at [path] without keeping it: for the one full-size bitmap the view holds while zoomed in, which is far too
     * large to sit among the cache's previews.
     */
    suspend fun loadUncached(path: String): ImageBitmap? = withContext(Dispatchers.IO) { reader(path) }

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
                ImageIO.read(file)?.toComposeImageBitmap()
                    ?: run { Log.w("ImageCache") { "unreadable image: $path" }; null }
            } catch (e: Exception) {
                Log.e("ImageCache", e) { "failed to read $path" }
                null
            }
        }

        /** About 36 full-size previews. */
        const val DEFAULT_MAX_BYTES = 256L * 1024 * 1024
    }
}
