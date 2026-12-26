package com.star.desktop.ui.dialogs

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.runComposeUiTest
import androidx.compose.ui.test.runDesktopComposeUiTest
import com.star.desktop.data.ExportRepository
import com.star.desktop.data.FrameRepository
import com.star.desktop.data.HorizonRepository
import com.star.desktop.data.ImageCache
import com.star.desktop.data.OutlierRepository
import com.star.desktop.data.ProcessingRepository
import com.star.desktop.domain.InteractionMode
import com.star.desktop.ui.app.AppViewModel
import com.star.desktop.ui.components.LocalReduceMotion
import com.star.desktop.ui.components.LocalUnderModal
import com.star.desktop.ui.components.StarIndeterminateBar
import com.star.desktop.ui.components.StarSpinner
import com.star.desktop.ui.sequence.SequenceScreen
import com.star.desktop.ui.sequence.SequenceViewModel
import com.star.desktop.ui.sequence.edit.rememberAntsPhase
import com.star.desktop.ui.theme.StarTheme
import com.star.proto.SessionInfo
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import kotlin.io.path.createTempDirectory
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking

/** The Processing heading's robot: the gear turns once every 4 s while the window is up (A2). */
@OptIn(ExperimentalTestApi::class)
class ProcessingArtTest {
    @Test
    fun processingArtTurnsWhileOpen() = runComposeUiTest {
        var angle: () -> Float = { -1f }
        mainClock.autoAdvance = false
        setContent {
            val a = rememberGearAngle()
            angle = a
            ProcessingRobot(a)
        }
        mainClock.advanceTimeByFrame()
        mainClock.advanceTimeByFrame()
        val start = angle()
        mainClock.advanceTimeBy(1000, ignoreFrameDuration = true)
        mainClock.advanceTimeByFrame()
        val oneSecond = angle()
        mainClock.advanceTimeBy(1000, ignoreFrameDuration = true)
        mainClock.advanceTimeByFrame()
        val twoSeconds = angle()
        assertTrue(start < 20f, "starts near 0, was $start")
        assertEquals(90f, oneSecond, 20f)
        assertEquals(180f, twoSeconds, 20f)
    }

    @Test
    fun shownGearStepsOnATickNotOnEveryFrame() = runComposeUiTest {
        var angle: () -> Float = { -1f }
        mainClock.autoAdvance = false
        setContent {
            val a = rememberGearAngle()
            angle = a
            ProcessingRobot(a)
        }
        mainClock.advanceTimeByFrame()
        var last = angle()
        var changes = 0
        repeat(62) { // one second of 16 ms frames
            mainClock.advanceTimeBy(16, ignoreFrameDuration = true)
            val now = angle()
            if (now != last) changes++
            last = now
        }
        // An infinite transition changes the angle on every frame (about 60 a second), which keeps a software renderer redrawing.
        assertTrue(changes in 1..20, "angle changed $changes times in a second")
    }

    @Test
    fun reduceMotionKeepsGearStillAndClockIdle() = runComposeUiTest {
        var angle: () -> Float = { -1f }
        setContent {
            androidx.compose.runtime.CompositionLocalProvider(com.star.desktop.ui.components.LocalReduceMotion provides true) {
                val a = rememberGearAngle()
                angle = a
                ProcessingRobot(a)
            }
        }
        mainClock.advanceTimeBy(2000, ignoreFrameDuration = true)
        assertEquals(0f, angle())
        mainClock.autoAdvance = true
        waitForIdle()
    }

    @Test
    fun hiddenWindowKeepsGearStillAndClockIdle() = runComposeUiTest {
        val showingState = androidx.compose.runtime.mutableStateOf(false)
        var angle: () -> Float = { -1f }
        mainClock.autoAdvance = false
        setContent {
            androidx.compose.runtime.CompositionLocalProvider(LocalWindowShowing provides showingState.value) {
                val a = rememberGearAngle()
                angle = a
                ProcessingRobot(a)
            }
        }
        mainClock.advanceTimeBy(2000, ignoreFrameDuration = true)
        assertEquals(0f, angle(), "a hidden window turns no gear")
        mainClock.autoAdvance = true
        waitForIdle() // returns only when no endless transition keeps the clock busy
        // Shown again: the recomposition and the transition's first frame come on the next frames,
        // so measure the turn from there, as processingArtTurnsWhileOpen does.
        mainClock.autoAdvance = false
        showingState.value = true
        repeat(4) { mainClock.advanceTimeByFrame() } // recompose, then the transition's first frames
        val start = angle()
        mainClock.advanceTimeBy(1000, ignoreFrameDuration = true)
        mainClock.advanceTimeByFrame()
        assertTrue(start < 20f, "starts near 0 once shown, was $start")
        assertEquals(90f, angle() - start, 30f)
    }

    @Test
    fun hiddenWindowLeavesTheWholeSequenceScreenIdleDuringARun() = sequenceScreenGoesIdle(showing = false)

    @Test
    fun reducedMotionLeavesTheWholeSequenceScreenIdleDuringARun() = sequenceScreenGoesIdle(reduceMotion = true)

    @Test
    fun theScreenUnderTheProcessingWindowGoesIdle() = sequenceScreenGoesIdle(underModal = true)

    /**
     * The sequence screen, in each of its modes, with a run going. It runs on a helper thread that is abandoned if it spins:
     * `runComposeUiTest` has no time limit of its own, and an endless animation keeps `waitForIdle` from ever returning.
     */
    private fun sequenceScreenGoesIdle(showing: Boolean = true, reduceMotion: Boolean = false, underModal: Boolean = false) {
        val home = createTempDirectory("star-spinners").toFile()
        val realHome = System.getProperty("user.home")
        val realStard = System.getProperty("star.stard.path")
        System.setProperty("user.home", home.path)
        System.setProperty("star.stard.path", File(home, "no-stard").path)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val app = AppViewModel(scope, releaseCheck = { null })
            val processing = ProcessingRepository(scope) { null }
            val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(5).setImageWidth(100).setImageHeight(100).build()
            val vm = SequenceViewModel(
                scope, info, FrameRepository { null }, processing, OutlierRepository { null }, ImageCache(), ExportRepository { null }, HorizonRepository { null },
            )
            runBlocking { processing.startClaimedRun { true } }
            val finished = AtomicBoolean(false)
            val failure = AtomicReference<Throwable?>(null)
            val runner = thread(isDaemon = true, name = "ProcessingArtTest") {
                try {
                    runDesktopComposeUiTest(width = 1400, height = 1000) {
                        setContent {
                            CompositionLocalProvider(
                                LocalWindowShowing provides showing, LocalReduceMotion provides reduceMotion, LocalUnderModal provides underModal,
                            ) {
                                StarTheme { SequenceScreen(app, vm) }
                            }
                        }
                        for (mode in InteractionMode.entries) {
                            vm.setMode(mode)
                            waitForIdle()
                            onNodeWithTag("processing.stop_or_resume", useUnmergedTree = true).assertExists()
                        }
                    }
                    finished.set(true)
                } catch (t: Throwable) {
                    failure.set(t)
                }
            }
            runner.join(60_000)
            failure.get()?.let { throw it }
            assertTrue(finished.get(), "waitForIdle did not return within 60 s: something on the sequence screen is still animating")
        } finally {
            scope.cancel()
            System.setProperty("user.home", realHome)
            if (realStard == null) System.clearProperty("star.stard.path") else System.setProperty("star.stard.path", realStard)
            home.deleteRecursively()
        }
    }

    @Test
    fun spinnerAndBarAndAntsStandStillWhenTheWindowIsHidden() = runComposeUiTest {
        var phase: () -> Float = { -1f }
        setContent {
            CompositionLocalProvider(LocalWindowShowing provides false) {
                StarSpinner()
                StarIndeterminateBar()
                phase = rememberAntsPhase()
            }
        }
        waitForIdle()
        assertEquals(0f, phase())
    }

    @Test
    fun gearAngleIsOneLinearTurnPerFourSeconds() {
        assertEquals(0f, ProcessingRobotGeometry.gearAngle(0))
        assertEquals(90f, ProcessingRobotGeometry.gearAngle(1000))
        assertEquals(180f, ProcessingRobotGeometry.gearAngle(2000))
        assertEquals(0f, ProcessingRobotGeometry.gearAngle(4000))
        assertEquals(45f, ProcessingRobotGeometry.gearAngle(4500))
    }

    @Test
    fun geometryMatchesTheGuiAndSpinnerIsGone() {
        assertEquals(56, ProcessingRobotGeometry.BOX)
        val src = File("src/main/kotlin/com/star/desktop/ui/dialogs/ProcessingModal.kt").readText()
        assertTrue(src.contains("testTag(\"processing.modal\")"))
        assertFalse(src.contains("CircularProgressIndicator("))
        val gui = File("../gui/star/ProcessingModalView.swift")
        if (gui.exists()) {
            val swift = gui.readText()
            assertTrue(swift.contains("static let hubX: CGFloat = ${ProcessingRobotGeometry.HUB_X}"))
            assertTrue(swift.contains("static let hubY: CGFloat = ${ProcessingRobotGeometry.HUB_Y}"))
            assertTrue(swift.contains("static let gearSize: CGFloat = ${ProcessingRobotGeometry.GEAR_SIZE}"))
        }
    }
}
