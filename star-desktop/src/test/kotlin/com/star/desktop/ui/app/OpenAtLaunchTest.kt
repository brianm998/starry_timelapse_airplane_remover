package com.star.desktop.ui.app

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertNull

/**
 * A path given to the launcher is opened while the view model is still being constructed (`autoOpenPath`), so everything that open
 * touches has to exist by then: `_sequenceInUse` did not, and the app died at launch with a NullPointerException.
 */
class OpenAtLaunchTest {
    private val home = Files.createTempDirectory("star-open-at-launch").toFile()
    private val realHome = System.getProperty("user.home")
    private val realStard = System.getProperty("star.stard.path")

    @BeforeTest fun setUp() {
        System.setProperty("user.home", home.absolutePath)
        // The view model's engine looks for a stard when it is built, and a test machine may have none. It is never started.
        val stard = java.io.File(home, "stard").apply { createNewFile(); setExecutable(true) }
        System.setProperty("star.stard.path", stard.absolutePath)
    }

    @AfterTest fun tearDown() {
        System.setProperty("user.home", realHome)
        if (realStard == null) System.clearProperty("star.stard.path") else System.setProperty("star.stard.path", realStard)
        home.deleteRecursively()
    }

    private fun launchWith(path: java.io.File) {
        // A scope already cancelled: nothing the view model launches runs, so what is tested is what construction itself does.
        val scope = CoroutineScope(Job().apply { cancel() })
        try {
            val vm = AppViewModel(scope, autoOpenPath = path.absolutePath, releaseCheck = { null })
            assertNull(vm.sequenceInUse.value)
            assertNull(vm.error.value)
        } finally {
            scope.cancel()
        }
    }

    @Test fun aSequenceFolder() = launchWith(java.io.File(home, "night").apply { mkdirs() })

    @Test fun aVideo() = launchWith(java.io.File(home, "night.mov").apply { createNewFile() })

    @Test fun aSavedConfig() = launchWith(java.io.File(home, "config.json").apply { createNewFile() })
}
