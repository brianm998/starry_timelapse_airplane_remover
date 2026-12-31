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
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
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
import com.star.desktop.domain.ProcessingButtonsLayout
import com.star.desktop.domain.ViewModes
import com.star.desktop.i18n.Strings
import com.star.desktop.i18n.localized
import com.star.desktop.ui.app.AppViewModel
import com.star.proto.FrameViewMode
import com.star.proto.SessionInfo
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** From `COMPACT` on the pickers lose "with" and "frames", and at `MENUS` they are drop-down menus (the gui's `BottomBarPickersTests`). */
@OptIn(ExperimentalTestApi::class)
class BottomBarPickersTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    private val home = java.nio.file.Files.createTempDirectory("star-bottom-pickers").toFile()
    private val realHome = System.getProperty("user.home")
    private val realStard = System.getProperty("star.stard.path")
    private val realLanguage = Strings.languageOverride

    // An `AppViewModel` reads and writes the preferences under the home, and looks for a stard (never started here).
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

    private fun model(mode: InteractionMode = InteractionMode.EDIT): SequenceViewModel {
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(100).setImageWidth(100).setImageHeight(100).build()
        val vm = SequenceViewModel(
            scope, info, FrameRepository { null }, ProcessingRepository(scope) { null }, OutlierRepository { null }, ImageCache(),
            ExportRepository { null }, HorizonRepository { null },
        )
        vm.setMode(mode)
        return vm
    }

    private var level by mutableStateOf(BottomBarLevel.FULL)

    private fun ComposeUiTest.pickers(vm: SequenceViewModel) = setContent {
        CompositionLocalProvider(LocalBottomBarLevel provides level) {
            val mode = bottomBarContent(vm).mode
            Box(Modifier.wrapContentSize(Alignment.TopStart, unbounded = true).testTag("pickers")) { ModeAndViewPickers(vm, mode) }
        }
    }

    private fun ComposeUiTest.count(tag: String) = onAllNodesWithTag(tag, useUnmergedTree = true).fetchSemanticsNodes().size

    private fun ComposeUiTest.says(tag: String): String =
        onNodeWithTag(tag).fetchSemanticsNode().config.getOrNull(SemanticsProperties.Text)?.map { it.text }?.first().orEmpty()

    @Test fun withAndFramesShowOnlyAtFull() = runComposeUiTest {
        pickers(model())
        for (l in BottomBarLevel.entries) {
            level = l
            waitForIdle()
            val expected = if (l == BottomBarLevel.FULL) 1 else 0
            for (key in listOf("ui.with", "ui.frames")) {
                assertEquals(expected, onAllNodesWithText(localized(key)).fetchSemanticsNodes().size, "$l $key")
            }
        }
    }

    @Test fun theMenusShowTheCurrentChoiceAndChooseAsThePickersDo() = runComposeUiTest {
        val vm = model()
        level = BottomBarLevel.MENUS
        pickers(vm)
        assertEquals(localized(InteractionMode.EDIT.labelKey), says("mode.menu"))
        assertEquals("Original", says("view.menu"))
        assertEquals(0, count("mode.edit"), "the picker is not there")

        onNodeWithTag("mode.menu").performClick()
        for (tag in listOf("mode.edit", "mode.scrub", "mode.grid")) assertEquals(1, count(tag), tag)
        onNodeWithTag("mode.edit").assertIsSelected()
        onNodeWithTag("mode.scrub").assertIsNotSelected().performClick()
        waitForIdle()
        assertEquals(InteractionMode.SCRUB, vm.mode.value)
        assertEquals(localized(InteractionMode.SCRUB.labelKey), says("mode.menu"))
        assertEquals(0, count("mode.scrub"), "the menu closed")

        onNodeWithTag("view.menu").performClick()
        onNodeWithTag("view.original").assertIsSelected().assertIsEnabled()
        onNodeWithTag("view.final").assertIsNotSelected()
        onNodeWithTag("view.original").performClick()
        waitForIdle()
        assertEquals(FrameViewMode.VIEW_ORIGINAL, vm.viewMode.value)

        // a mode the picker does not list keeps its own name
        vm.setViewMode(FrameViewMode.VIEW_SUBTRACTION)
        waitForIdle()
        assertEquals(ViewModes.longName(FrameViewMode.VIEW_SUBTRACTION), says("view.menu"))
        onNodeWithTag("view.menu").performClick()
        onNodeWithTag("view.original").assertIsNotSelected().performClick()
        waitForIdle()
        assertEquals(FrameViewMode.VIEW_ORIGINAL, vm.viewMode.value)
    }

    @Test fun processedIsOffWhenTheFrameHasNoProcessedImage() = runComposeUiTest {
        level = BottomBarLevel.MENUS
        pickers(model())
        onNodeWithTag("view.menu").performClick()
        onNodeWithTag("view.final").assertIsNotEnabled()
        onNodeWithTag("view.original").assertIsEnabled()
    }

    @Test fun theLeftSideIsNoWiderThanTheLevelSaysInEveryLanguage() {
        val languages = Strings.languages.map { it.code }
        assertEquals(22, languages.size)
        for (code in languages) {
            Strings.setOverride(code)
            runComposeUiTest {
                val vm = model()
                var needed = mapOf<BottomBarLevel, Dp>()
                setContent {
                    val content = bottomBarContent(vm)
                    needed = BottomBarLevel.entries.associateWith { bottomBarLeftWidth(it, content.unlistedView) }
                    CompositionLocalProvider(LocalBottomBarLevel provides level) {
                        Box(Modifier.wrapContentSize(Alignment.TopStart, unbounded = true).testTag("pickers")) {
                            ModeAndViewPickers(vm, content.mode)
                        }
                    }
                }
                for (view in listOf(FrameViewMode.VIEW_ORIGINAL, FrameViewMode.VIEW_PROCESSED, FrameViewMode.VIEW_SUBTRACTION)) {
                    vm.setViewMode(view)
                    for (mode in InteractionMode.entries) {
                        vm.setMode(mode)
                        for (l in BottomBarLevel.entries) {
                            level = l
                            waitForIdle()
                            val width = onNodeWithTag("pickers").getUnclippedBoundsInRoot().width
                            assertTrue(width <= needed.getValue(l) + 0.5.dp, "$code $mode $view $l: $width over ${needed.getValue(l)}")
                        }
                    }
                }
            }
        }
    }

    private var width by mutableStateOf(700)

    @Test fun theIdleEnglishBarFitsIn700AndScrollsIn500() = runComposeUiTest {
        val app = AppViewModel(scope, releaseCheck = { null })
        val vm = model()
        setContent {
            Box(Modifier.wrapContentSize(Alignment.TopStart, unbounded = true)) {
                BottomControls(app, vm, Modifier.requiredWidth(width.dp))
            }
        }
        fun bounds(tag: String) = onNodeWithTag(tag, useUnmergedTree = true).getUnclippedBoundsInRoot()
        assertTrue(bounds("bottom.right").right <= bounds("bottom.bar").right + 1.dp, "scrolls at 700: ${bounds("bottom.right")}")

        width = 500
        waitForIdle()
        assertTrue(bounds("bottom.left").left >= bounds("bottom.bar").left - 1.dp, "${bounds("bottom.left")}")
        onNodeWithTag("bottom.right", useUnmergedTree = true).performScrollTo()
        waitForIdle()
        assertTrue(bounds("bottom.right").right <= bounds("bottom.bar").right + 1.dp, "${bounds("bottom.right")}")
    }

    /** Prints the least width each language's edit bar needs without scrolling, idle and during a run. */
    @Test fun printTheLeastWidthsPerLanguage() {
        for (code in Strings.languages.map { it.code }) {
            Strings.setOverride(code)
            runComposeUiTest {
                var widths = listOf<Int>()
                setContent {
                    widths = listOf(false, true).map { running ->
                        val buttons = ProcessingButtonsLayout.current(running, false, 0, 100, false)
                        bottomBarWidth(BottomBarContent(InteractionMode.EDIT, running, buttons), BottomBarLevel.MENUS).value.toInt() + 1
                    }
                }
                waitForIdle()
                println("BOTTOMBAR-MIN $code idle ${widths[0]} running ${widths[1]}")
            }
        }
    }
}
