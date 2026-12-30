// SPDX-License-Identifier: GPL-3.0-or-later
package com.star.desktop.engine

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import java.io.File
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

/** Which scratch folder the tests against a real stard use, and what is left of it afterwards. No stard is started. */
class InteropScratchTest {
    private val appDefault = File(System.getProperty("user.home"), ".star-scratch")

    private fun InteropScratch.engineLog() = File(engine(CoroutineScope(SupervisorJob())).engineLogPath)

    @Test
    fun aNamedFolderIsUsedAndLeftInPlace() {
        val tmp = Files.createTempDirectory("star-scratch-test").toFile()
        try {
            val named = File(tmp, "scratch").apply { mkdirs() }
            InteropScratch(named.absolutePath).use { scratch ->
                assertEquals(named, scratch.dir)
                assertEquals(File(named, "logs/stard.log"), scratch.engineLog())
            }
            assertTrue(named.isDirectory, "the folder belongs to whoever named it")
        } finally {
            tmp.deleteRecursively()
        }
    }

    @Test
    fun withoutOneATemporaryFolderIsUsedAndRemoved() {
        val outside = Files.createTempDirectory("star-scratch-outside").toFile()
        try {
            val kept = File(outside, "kept").apply { writeText("x") }
            val scratch = InteropScratch(null)
            val dir = scratch.use {
                assertNotEquals(appDefault.absoluteFile, it.dir)
                assertEquals(File(it.dir, "logs/stard.log"), it.engineLog())
                // what stard leaves behind: a session holding output, and here a link out of the folder
                File(it.dir, "session/output").apply { mkdirs() }.resolve("frame.tif").writeText("x")
                Files.createSymbolicLink(File(it.dir, "session/link").toPath(), outside.toPath())
                it.dir
            }
            assertFalse(dir.exists(), "the temporary folder is still there")
            assertTrue(kept.exists(), "a link was followed out of the scratch folder")
        } finally {
            outside.deleteRecursively()
        }
    }

    /** The app's own default stays in the user's home: only the tests go elsewhere. */
    @Test
    fun theAppsDefaultIsUnchanged() {
        assertEquals(appDefault.absolutePath, DaemonProcess.defaultScratchDir())
    }
}
