package com.star.desktop.ui.sequence

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.requiredWidth
import androidx.compose.foundation.layout.wrapContentSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.runComposeUiTest
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.width
import com.star.desktop.data.ExportRepository
import com.star.desktop.data.FrameRepository
import com.star.desktop.data.HorizonRepository
import com.star.desktop.data.ImageCache
import com.star.desktop.data.OutlierRepository
import com.star.desktop.data.ProcessingRepository
import com.star.desktop.domain.InteractionMode
import com.star.desktop.i18n.Strings
import com.star.desktop.ui.app.AppViewModel
import com.star.proto.FrameProcessingState
import com.star.proto.FrameStateEvent
import com.star.proto.ProgressEvent
import com.star.proto.SessionInfo
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * From [BottomBarLevel.COMPACT] on the bar's buttons are icons and the frame number is its digits, saying the same words and doing the same
 * things (the gui's `BottomBarButtonsTests`).
 */
@OptIn(ExperimentalTestApi::class)
class BottomBarButtonsTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    private val home = java.nio.file.Files.createTempDirectory("star-bottom-buttons").toFile()
    private val realHome = System.getProperty("user.home")
    private val realStard = System.getProperty("star.stard.path")
    private val realLanguage = Strings.languageOverride

    @BeforeTest fun setUp() {
        System.setProperty("user.home", home.absolutePath)
        val stard = java.io.File(home, "stard").apply { createNewFile(); setExecutable(true) }
        System.setProperty("star.stard.path", stard.absolutePath)
        Strings.setOverride("en")
    }

    @AfterTest fun tearDown() {
        scope.cancel()
        Strings.setOverride(realLanguage)
        System.setProperty("user.home", realHome)
        if (realStard == null) System.clearProperty("star.stard.path") else System.setProperty("star.stard.path", realStard)
        home.deleteRecursively()
    }

    private val app by lazy { AppViewModel(scope, releaseCheck = { null }) }

    private fun model(running: Boolean = false, complete: Boolean = false): SequenceViewModel {
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(FRAMES).setImageWidth(100).setImageHeight(100).build()
        val processing = ProcessingRepository(scope) { null }
        val vm = SequenceViewModel(
            scope, info, FrameRepository { null }, processing, OutlierRepository { null }, ImageCache(),
            ExportRepository { null }, HorizonRepository { null },
        )
        vm.setMode(InteractionMode.EDIT)
        val state = if (complete) FrameProcessingState.FPS_COMPLETE else FrameProcessingState.FPS_UNPROCESSED
        repeat(FRAMES) {
            processing.fold(ProgressEvent.newBuilder().setFrameState(FrameStateEvent.newBuilder().setFrameIndex(it).setState(state)).build())
        }
        if (running) runBlocking { processing.startClaimedRun { true } }
        return vm
    }

    private var level by mutableStateOf(BottomBarLevel.FULL)

    private fun ComposeUiTest.buttons(vm: SequenceViewModel) {
        setContent {
            CompositionLocalProvider(LocalBottomBarLevel provides level) { ProcessingButtons(app, vm) }
        }
        waitForIdle()
    }

    private var picked = -1

    private fun ComposeUiTest.frameNumber() {
        setContent {
            CompositionLocalProvider(LocalBottomBarLevel provides level) { EditableFrameNumber(1234, FRAMES, onSet = { picked = it }) }
        }
        waitForIdle()
    }

    private fun ComposeUiTest.button(words: String) = onNode(hasText(words) and hasClickAction())

    private fun ComposeUiTest.width(words: String): Dp = button(words).getUnclippedBoundsInRoot().width

    private fun ComposeUiTest.says(tag: String): String =
        onNodeWithTag(tag, useUnmergedTree = true).fetchSemanticsNode().config.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text }.orEmpty()

    /** The width of an icon button: the least a button is. */
    private val iconButton = 58.dp

    @Test fun theButtonsAreIconsWhenTight() {
        for ((words, vm) in listOf("Process frames" to { model() }, "Show Progress" to { model(running = true) }, "Render Video" to { model(complete = true) })) {
            runComposeUiTest {
                level = BottomBarLevel.FULL
                buttons(vm())
                assertTrue(width(words) > iconButton, "$words: ${width(words)}")
                for (tight in BottomBarLevel.entries.drop(1)) {
                    level = tight
                    waitForIdle()
                    assertTrue(width(words) <= iconButton + 0.5.dp, "$tight $words: ${width(words)}")
                }
            }
        }
    }

    @Test fun eachIconButtonDoesWhatTheWordedOneDoes() {
        for (l in BottomBarLevel.entries) {
            runComposeUiTest {
                level = l
                val vm = model()
                buttons(vm)
                button("Process frames").assertIsEnabled().performClick()
                waitForIdle()
                assertTrue(app.showSettings.value, "$l")
                app.closeSettings()
            }
            runComposeUiTest {
                level = l
                val vm = model(running = true)
                vm.dismissProcessingModal()
                buttons(vm)
                button("Show Progress").assertIsEnabled().performClick()
                waitUntil { vm.showProcessingModal.value }
                assertFalse(app.showSettings.value, "$l")
            }
            runComposeUiTest {
                level = l
                buttons(model(complete = true))
                onNodeWithTag("process.frames").assertDoesNotExist()
                button("Render Video").assertIsEnabled().performClick()
                waitForIdle()
                assertTrue(app.showRenderVideo.value, "$l")
                app.closeRenderVideo()
            }
        }
    }

    @Test fun theFrameNumberSaysFrameNAndAClickOpensTheEditorAtEveryLevel() {
        for (l in BottomBarLevel.entries) {
            runComposeUiTest {
                level = l
                frameNumber()
                assertEquals("frame 1234", says("frame.number"), "$l")
                val bounds = onNodeWithTag("frame.number", useUnmergedTree = true).getUnclippedBoundsInRoot()
                if (l == BottomBarLevel.FULL) assertTrue(bounds.width > 60.dp, "$bounds") else assertTrue(bounds.width < 50.dp, "$l $bounds")
                onNodeWithTag("frame.number", useUnmergedTree = true).performClick()
                waitForIdle()
                onNode(hasSetTextAction()).assertTextContains("1234")
            }
        }
    }

    @Test fun aHalfTypedFrameNumberSurvivesAChangeOfLevel() = runComposeUiTest {
        level = BottomBarLevel.FULL
        frameNumber()
        onNodeWithTag("frame.number", useUnmergedTree = true).performClick()
        waitForIdle()
        onNode(hasSetTextAction()).performTextClearance()
        onNode(hasSetTextAction()).performTextInput("4")
        for (next in BottomBarLevel.entries + BottomBarLevel.entries.reversed()) {
            level = next
            waitForIdle()
            onNode(hasSetTextAction()).assertTextContains("4")
        }
        assertEquals(-1, picked)
    }

    private var width by mutableStateOf(2000.dp)
    private var needed: Map<BottomBarLevel, Dp> = emptyMap()

    @Test fun theRowIsNoWiderThanTheLevelSaysInEveryLanguage() {
        assertEquals(22, Strings.languages.size)
        for (vm in listOf({ model() }, { model(running = true) }, { model(complete = true) })) {
            runComposeUiTest {
                width = 2000.dp
                val sequence = vm()
                setContent {
                    val content = bottomBarContent(sequence)
                    needed = BottomBarLevel.entries.associateWith { bottomBarWidth(content, it) }
                    Box(Modifier.wrapContentSize(Alignment.TopStart, unbounded = true)) {
                        BottomControls(app, sequence, Modifier.requiredWidth(width))
                    }
                }
                waitForIdle()
                for (language in Strings.languages) {
                    Strings.setOverride(language.code)
                    waitForIdle()
                    for (l in BottomBarLevel.entries) {
                        // the bar's own padding is 12 on each side
                        width = needed.getValue(l) + 24.dp + 0.5.dp
                        waitForIdle()
                        val parts = listOf("bottom.left", "bottom.transport", "bottom.right")
                            .map { onNodeWithTag(it, useUnmergedTree = true).getUnclippedBoundsInRoot().width }.filter { it > 0.dp }
                        val row = parts.fold(0.dp) { a, b -> a + b } + BOTTOM_BAR_GAP * (parts.size - 1)
                        assertTrue(row <= needed.getValue(l) + 0.5.dp, "${language.code} $l: $row > ${needed.getValue(l)} $parts")
                    }
                }
            }
        }
    }

    private companion object {
        const val FRAMES = 3
    }
}
