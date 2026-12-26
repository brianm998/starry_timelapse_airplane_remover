package com.star.desktop.ui.app

import com.star.desktop.engine.EngineState
import com.star.desktop.engine.EngineStatus
import com.star.desktop.i18n.localized
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout

/** A `stard` that is missing or may not be run: the app still comes up, and says the engine is down. */
class MissingEngineTest {
    private val home = Files.createTempDirectory("star-missing-engine").toFile()
    private val realHome = System.getProperty("user.home")

    @BeforeTest fun setUp() { System.setProperty("user.home", home.absolutePath) }

    @AfterTest fun tearDown() {
        System.setProperty("user.home", realHome)
        home.deleteRecursively()
    }

    private fun missing(scope: CoroutineScope) = EngineState(scope, resolveBinary = { error("stard binary not found") })

    private fun <T> withScope(block: suspend (CoroutineScope) -> T): T = runBlocking {
        val scope = CoroutineScope(coroutineContext + Job())
        try {
            block(scope)
        } finally {
            scope.cancel()
        }
    }

    @Test fun startingWithNoBinaryFailsWithoutThrowing(): Unit = withScope { scope ->
        val engine = missing(scope)
        assertFalse(engine.start())
        assertEquals(localized("ui.engine_death.not_found"), assertIs<EngineStatus.Failed>(engine.status.value).message)
        assertFalse(engine.restart(), "Restart looks again, and fails the same way")
    }

    @Test fun theAppShowsTheEngineDownScreen(): Unit = withScope { scope ->
        val vm = AppViewModel(scope, releaseCheck = { null }, engine = missing(scope))
        val shown = withTimeout(10_000) { vm.engineDown.first { it != null } }
        assertEquals(localized("ui.engine_death.not_found"), shown)
        assertIs<AppScreen.Initial>(vm.screen.value)
    }
}
