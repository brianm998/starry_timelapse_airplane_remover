package com.star.desktop.domain

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class WorkingLocationTest {
    @Test fun theRunTakesFourTimesTheInput() {
        assertEquals(4_000L, WorkingLocation.runBytes(1_000))
    }

    @Test fun aJpegSequenceIsSizedByItsPixels() {
        val byPixels = WorkingLocation.runBytes(45_400_000, 19, 4240, 2832)
        assertTrue(byPixels >= (19.0 * 4240 * 2832 * WorkingLocation.INTERMEDIATE_BYTES_PER_PIXEL).toLong())
        assertTrue(byPixels > 3 * WorkingLocation.runBytes(45_400_000))
    }

    @Test fun theInputRatioIsAFloorAndUnknownSizesKeepIt() {
        assertEquals(4_000L, WorkingLocation.runBytes(1_000, 1, 1, 1))
        assertEquals(4_000L, WorkingLocation.runBytes(1_000, 19, 0, 2832))
    }

    @Test fun theImageSizeComesFromTheFirstHeader() {
        val dir = kotlin.io.path.createTempDirectory("seqsize").toFile()
        try {
            assertEquals(null, WorkingLocation.sequenceImageSize(dir))
            javax.imageio.ImageIO.write(java.awt.image.BufferedImage(2, 3, java.awt.image.BufferedImage.TYPE_INT_RGB), "png", File(dir, "a.png"))
            assertEquals(Pair(2, 3), WorkingLocation.sequenceImageSize(dir))
            assertEquals(1, WorkingLocation.sequenceImages(dir).size)
        } finally { dir.deleteRecursively() }
    }

    @Test fun aSequenceIsSizedByItsImagesOnly() {
        val dir = kotlin.io.path.createTempDirectory("seq").toFile()
        try {
            File(dir, "a.tif").writeBytes(ByteArray(100))
            File(dir, "b.JPG").writeBytes(ByteArray(50))
            File(dir, "notes.txt").writeBytes(ByteArray(999))
            File(dir, "sub").mkdir()
            assertEquals(150L, WorkingLocation.sequenceInputBytes(dir))
        } finally { dir.deleteRecursively() }
    }

    /** The folder the output is going to usually is not there yet; the volume is the nearest folder that is. */
    @Test fun freeSpaceIsReadFromTheNearestFolderThatExists() {
        val dir = kotlin.io.path.createTempDirectory("loc").toFile()
        try {
            val free = WorkingLocation.freeBytes(File(dir, "not/yet/here").path)
            assertNotNull(free)
            assertTrue(free > 0)
        } finally { dir.deleteRecursively() }
    }

    /**
     * The folder is the source's own, absolute. The source here has no drive letter, so on Windows "absolute" puts the current drive in front
     * of it (`D:\Volumes\x\shoots`) and the expected folder has to be resolved the same way rather than written out as a Unix path.
     */
    @Test fun beingBesideTheSourceIsTheSourcesFolder() {
        assertEquals(File("/Volumes/x/shoots").absoluteFile.path, WorkingLocation.defaultFolder("/Volumes/x/shoots/clip.mov"))
    }

    @Test fun aRelativeSourceIsBesideItsWorkingDirectory() {
        assertEquals(File("").absoluteFile.path, WorkingLocation.defaultFolder("clip.mov"))
    }
}
