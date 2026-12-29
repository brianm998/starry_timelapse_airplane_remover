// SPDX-License-Identifier: GPL-3.0-or-later
package com.star.desktop.engine

import kotlinx.coroutines.CoroutineScope
import java.io.File
import java.nio.file.Files
import kotlin.io.path.ExperimentalPathApi
import kotlin.io.path.deleteRecursively

/**
 * The scratch folder [InteropIntegrationTest] gives its stard processes, in place of the user's `~/.star-scratch`: there a session with
 * no output folder renders into the scratch folder, stard's cleanup keeps it, and every test run would add gigabytes.
 *
 * [given] (`-Dstar.it.scratch`) is used as it is and left for whoever named it to remove. Without it a temporary folder is made when
 * first needed, and [close] removes it.
 */
class InteropScratch(given: String?) : AutoCloseable {
    private val named: File? = given?.takeIf { it.isNotBlank() }?.let { File(it).absoluteFile }
    private var temporary: File? = null

    val dir: File
        get() = named ?: temporary ?: Files.createTempDirectory("star-it-scratch").toFile().also { temporary = it }

    /** An engine whose stard works in [dir]. */
    fun engine(scope: CoroutineScope) = EngineState(scope, scratchDir = dir.absolutePath)

    /** Symbolic links are removed, never followed: what they point at is not the tests' to delete. */
    @OptIn(ExperimentalPathApi::class)
    override fun close() {
        temporary?.toPath()?.deleteRecursively()
        temporary = null
    }
}
