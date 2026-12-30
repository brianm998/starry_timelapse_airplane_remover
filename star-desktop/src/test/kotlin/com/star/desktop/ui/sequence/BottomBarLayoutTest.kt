package com.star.desktop.ui.sequence

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.requiredWidth
import androidx.compose.foundation.layout.wrapContentSize
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.runComposeUiTest
import androidx.compose.ui.unit.DpRect
import androidx.compose.ui.unit.dp
import com.star.desktop.data.ExportRepository
import com.star.desktop.data.FrameRepository
import com.star.desktop.data.HorizonRepository
import com.star.desktop.data.ImageCache
import com.star.desktop.data.OutlierRepository
import com.star.desktop.data.ProcessingRepository
import com.star.desktop.domain.InteractionMode
import com.star.desktop.ui.app.AppViewModel
import com.star.proto.SessionInfo
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlin.math.abs
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * The bar under the frame is one row [BOTTOM_BAR_HEIGHT] high at any width, and scrolls when it cannot fit (the gui's
 * `BottomBarLayoutTests`).
 */
@OptIn(ExperimentalTestApi::class)
class BottomBarLayoutTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val widths = listOf(500, 800, 1100, 1300, 2000)

    private val home = java.nio.file.Files.createTempDirectory("star-bottom-bar").toFile()
    private val realHome = System.getProperty("user.home")
    private val realStard = System.getProperty("star.stard.path")

    // An `AppViewModel` reads and writes the preferences under the home, and looks for a stard (never started here).
    @BeforeTest fun setUp() {
        System.setProperty("user.home", home.absolutePath)
        val stard = java.io.File(home, "stard").apply { createNewFile(); setExecutable(true) }
        System.setProperty("star.stard.path", stard.absolutePath)
    }

    @AfterTest fun tearDown() {
        scope.cancel()
        System.setProperty("user.home", realHome)
        if (realStard == null) System.clearProperty("star.stard.path") else System.setProperty("star.stard.path", realStard)
        home.deleteRecursively()
    }

    private fun model(mode: InteractionMode): SequenceViewModel {
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(100).setImageWidth(100).setImageHeight(100).build()
        val vm = SequenceViewModel(
            scope, info, FrameRepository { null }, ProcessingRepository(scope) { null }, OutlierRepository { null }, ImageCache(),
            ExportRepository { null }, HorizonRepository { null },
        )
        vm.setMode(mode)
        return vm
    }

    private var width by mutableStateOf(500)

    private fun ComposeUiTest.show(vm: SequenceViewModel) {
        val app = AppViewModel(scope, releaseCheck = { null })
        setContent {
            Box(Modifier.wrapContentSize(Alignment.TopStart, unbounded = true)) {
                BottomControls(app, vm, Modifier.requiredWidth(width.dp))
            }
        }
    }

    private fun ComposeUiTest.bounds(tag: String): DpRect = onNodeWithTag(tag, useUnmergedTree = true).getUnclippedBoundsInRoot()

    private val DpRect.middle get() = (top + bottom) / 2

    private fun near(a: androidx.compose.ui.unit.Dp, b: androidx.compose.ui.unit.Dp) = abs((a - b).value) <= 1f

    @Test fun oneRowAtEveryWidthInEveryMode() {
        for (mode in InteractionMode.entries) {
            runComposeUiTest {
                width = widths.first()
                show(model(mode))
                for (w in widths + widths.reversed()) {
                    width = w
                    waitForIdle()
                    val bar = bounds("bottom.bar")
                    assertTrue(near(bar.bottom - bar.top, BOTTOM_BAR_HEIGHT), "$mode at $w: ${bar.bottom - bar.top}")
                    val parts = listOf("bottom.left", "bottom.transport", "bottom.right").map { bounds(it) }
                    for (p in parts) assertTrue(near(p.middle, bar.middle), "not in the one row, $mode at $w: $p in $bar")
                    assertTrue(parts[0].right <= parts[1].left, "$mode at $w: $parts")
                    assertTrue(parts[1].right <= parts[2].left, "$mode at $w: $parts")
                }
            }
        }
    }

    @Test fun theTransportIsCentredWhenItHasRoom() = runComposeUiTest {
        width = 2000
        show(model(InteractionMode.SCRUB))
        val bar = bounds("bottom.bar")
        val transport = bounds("bottom.transport")
        assertTrue(near((transport.left + transport.right) / 2, (bar.left + bar.right) / 2), "$transport in $bar")
    }

    @Test fun placement() {
        // room on both sides: centred
        assertEquals(BottomBarPlacement(1000, 350, 900), bottomBarPlacement(1000, 300, 300, 100, 8))
        // the right side reaches the middle: moved left just enough
        assertEquals(BottomBarPlacement(1000, 192, 500), bottomBarPlacement(1000, 100, 300, 500, 8))
        // the left side reaches the middle: moved right just enough
        assertEquals(BottomBarPlacement(1000, 508, 900), bottomBarPlacement(1000, 500, 300, 100, 8))
        // nothing fits: the row is as wide as its parts
        assertEquals(BottomBarPlacement(816, 308, 616), bottomBarPlacement(400, 300, 300, 200, 8))
        // an empty side takes no gap
        assertEquals(BottomBarPlacement(40, 0, 40), bottomBarPlacement(0, 0, 40, 0, 8))
    }

    @Test fun theBarSetsNoMinimumWidthAndScrollsToItsEnd() = runComposeUiTest {
        width = 100
        show(model(InteractionMode.EDIT))
        val narrow = bounds("bottom.bar")
        assertTrue(narrow.right - narrow.left <= 100.dp, "$narrow")

        width = 500
        waitForIdle()
        assertTrue(bounds("bottom.right").right > bounds("bottom.bar").right, "the edit bar should not fit in 500")
        onNodeWithTag("bottom.right", useUnmergedTree = true).performScrollTo()
        waitForIdle()
        // scrolling to the right part's end reaches the last item
        assertTrue(bounds("bottom.right").right <= bounds("bottom.bar").right + 1.dp, "${bounds("bottom.right")} ${bounds("bottom.bar")}")
    }

    @Test fun resizingKeepsAHalfTypedFrameNumber() = runComposeUiTest {
        // the test window is 1024 wide, so a click has to land inside it
        width = 800
        show(model(InteractionMode.EDIT))
        onNodeWithTag("frame.number", useUnmergedTree = true).performScrollTo().performClick()
        waitForIdle()
        val field = onNode(hasSetTextAction())
        field.performTextClearance()
        field.performTextInput("4")
        for (w in widths + widths.reversed()) {
            width = w
            waitForIdle()
            onNode(hasSetTextAction()).assertTextContains("4")
        }
    }

    @Test fun theLevelIsTheFirstThatFits() {
        val needed = { l: BottomBarLevel -> (1000 - l.ordinal * 100).dp }
        assertEquals(BottomBarLevel.FULL, BottomBarLevel.level(1000.dp, needed))
        assertEquals(BottomBarLevel.COMPACT, BottomBarLevel.level(999.dp, needed))
        assertEquals(BottomBarLevel.NO_SKIPS, BottomBarLevel.level(750.dp, needed))
        assertEquals(BottomBarLevel.MENUS, BottomBarLevel.level(10.dp, needed))
    }

    /**
     * The level comes from [bottomBarContent], which follows neither the current frame nor playback. Playing from
     * another mode switches to scrub (PlaybackTest), which is a mode change, so playback is checked from scrub.
     */
    @Test fun theLevelDoesNotFollowTheFrameOrPlayback() = runComposeUiTest {
        val vm = model(InteractionMode.EDIT)
        var content: BottomBarContent? = null
        var seen = listOf<androidx.compose.ui.unit.Dp>()
        setContent {
            val now = bottomBarContent(vm)
            content = now
            seen = BottomBarLevel.entries.map { bottomBarWidth(now, it) }
        }
        waitForIdle()
        val editing = content to seen
        vm.setCurrentIndex(99)
        waitForIdle()
        assertEquals(editing, content to seen)

        vm.setMode(InteractionMode.SCRUB)
        vm.setCurrentIndex(0)
        // slow enough that playback cannot reach the last frame, and stop, during the test
        vm.setPlaybackFps(1)
        waitForIdle()
        val scrubbing = content to seen
        vm.togglePlayback()
        waitForIdle()
        assertTrue(vm.isPlaying.value)
        assertEquals(scrubbing, content to seen)
        vm.stopPlayback()
    }
}
