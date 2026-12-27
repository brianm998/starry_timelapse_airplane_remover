package com.star.desktop.domain

import java.io.File

/**
 * Where a run's working files (`star_temp_<name>`), its output and, for a video, the extracted frames go, and whether the volume has room for
 * them. The daemon already puts all three under the config's `output_path`, so choosing a location is choosing that folder; this is only the
 * arithmetic the dialogs show before the user agrees to it.
 */
object WorkingLocation {
    /**
     * Peak disk use over a run as a multiple of the input sequence's size: the output plus the working files, which coexist while it runs.
     * Measured on a real sequence (4.13x), rounded down as `DiskSpaceCheck.peakToInputRatio` in StarCore does, which this mirrors.
     */
    const val PEAK_TO_INPUT_RATIO = 4.0

    /** Output size as a multiple of the input's: `DiskSpaceCheck.outputToInputRatio` in StarCore, which this copies. */
    const val OUTPUT_TO_INPUT_RATIO = 1.14

    /**
     * Bytes of working files per input pixel once intermediates are lossless TIFFs (decision 0872): `DiskSpaceCheck.intermediateBytesPerPixel`
     * in StarCore, which this copies. Measured 2026-12-11 (a7sii_10, selective run, 6.28 bytes/pixel rounded up); see its doc comment there.
     */
    const val INTERMEDIATE_BYTES_PER_PIXEL = 6.3

    private val IMAGE_EXTS = setOf("jpg", "jpeg", "tif", "tiff", "png")

    /** What the run needs on top of [inputBytes] already being on disk (a sequence's own files are there before it starts). */
    fun runBytes(inputBytes: Long, frameCount: Int = 0, width: Int = 0, height: Int = 0): Long {
        val byInput = inputBytes * PEAK_TO_INPUT_RATIO
        if (frameCount <= 0 || width <= 0 || height <= 0) return Math.round(byInput)
        val pixels = frameCount.toDouble() * width * height
        return Math.round(maxOf(byInput, inputBytes * OUTPUT_TO_INPUT_RATIO + pixels * INTERMEDIATE_BYTES_PER_PIXEL))
    }

    /** The image files directly in [dir], in name order: the set [sequenceInputBytes] adds up. */
    fun sequenceImages(dir: File): List<File> =
        (dir.listFiles()?.filter { it.isFile && it.extension.lowercase() in IMAGE_EXTS } ?: emptyList()).sortedBy { it.name }

    /** The pixel size of the first image in [dir], from its header (no decode), and the image count; null when there is none or it cannot be read. */
    fun sequenceImageSize(dir: File): Pair<Int, Int>? {
        for (f in sequenceImages(dir).take(1)) {
            val size = try {
                javax.imageio.ImageIO.createImageInputStream(f)?.use { input ->
                    val readers = javax.imageio.ImageIO.getImageReaders(input)
                    if (!readers.hasNext()) return@use null
                    val reader = readers.next()
                    try {
                        reader.input = input
                        Pair(reader.getWidth(0), reader.getHeight(0))
                    } finally {
                        reader.dispose()
                    }
                }
            } catch (e: Exception) { null }
            return size
        }
        return null
    }

    /** Total size of the image files directly in [dir], which is what the output and the working files are sized by. */
    fun sequenceInputBytes(dir: File): Long =
        dir.listFiles()?.filter { it.isFile && it.extension.lowercase() in IMAGE_EXTS }?.sumOf { it.length() } ?: 0L

    /**
     * Free bytes on the volume that holds [path], or null when that cannot be told. The folder usually does not exist yet, and asking about a
     * path that is not there answers 0, so this asks the nearest ancestor that is.
     */
    fun freeBytes(path: String): Long? {
        var f: File? = File(path).absoluteFile
        while (f != null && !f.exists()) f = f.parentFile
        val free = f?.usableSpace ?: return null
        return if (free > 0 || f.totalSpace > 0) free else null
    }

    /**
     * What the dialogs show as available: what the daemon says, since it counts as StarCore's own disk check does (on a Mac, including what the
     * system would purge to make room: the JVM does not, and the desktop reported a shortage the gui did not, S9), and this machine's
     * [freeBytes] when the daemon cannot say, is too old to be asked, or is not there ([local] is that count, a parameter for the tests).
     */
    suspend fun freeBytesAsTheDaemonCountsThem(path: String, ask: suspend (String) -> Long?, local: (String) -> Long? = ::freeBytes): Long? =
        (try { ask(path) } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { null }) ?: local(path)

    /** The folder the frames, output and working files go under unless the user chooses another: beside the source, as before. */
    fun defaultFolder(source: String): String = File(source).absoluteFile.parent ?: source
}
