package com.star.desktop.ui.sequence

import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.runComposeUiTest
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.width
import com.star.desktop.data.ExportRepository
import com.star.desktop.data.FrameRepository
import com.star.desktop.data.HorizonRepository
import com.star.desktop.data.ImageCache
import com.star.desktop.data.OutlierRepository
import com.star.desktop.data.ProcessingRepository
import com.star.desktop.engine.EngineState
import com.star.desktop.i18n.Strings
import com.star.desktop.ui.app.AppScreen
import com.star.desktop.ui.app.AppViewModel
import com.star.desktop.ui.app.handleGlobalKey
import com.star.proto.SessionInfo
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** A tight bar's transport leaves out first / last frame and then the fast-skip pair, and keeps every key (the gui's `BottomBarTransportTests`). */
@OptIn(ExperimentalTestApi::class, ExperimentalComposeUiApi::class)
class BottomBarTransportTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    private val home = java.nio.file.Files.createTempDirectory("star-bottom-transport").toFile()
    private val realHome = System.getProperty("user.home")
    private val realLanguage = Strings.languageOverride

    @BeforeTest fun setUp() {
        System.setProperty("user.home", home.absolutePath)
        Strings.setOverride("en")
    }

    @AfterTest fun tearDown() {
        scope.cancel()
        Strings.setOverride(realLanguage)
        System.setProperty("user.home", realHome)
        home.deleteRecursively()
    }

    private fun sequence(): SequenceViewModel {
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(FRAMES).setImageWidth(100).setImageHeight(100).build()
        return SequenceViewModel(
            scope, info, FrameRepository { null }, ProcessingRepository(scope) { null }, OutlierRepository { null },
            ImageCache(), ExportRepository { null }, HorizonRepository { null },
        )
    }

    private var level by mutableStateOf(BottomBarLevel.FULL)

    private fun ComposeUiTest.buttons(): List<String> =
        onAllNodes(hasClickAction() and hasAnyAncestor(hasTestTag("bottom.transport")), useUnmergedTree = true)
            .fetchSemanticsNodes()
            .flatMap { node -> node.children.ifEmpty { listOf(node) } }
            .map { it.config.getOrNull(SemanticsProperties.Text)?.joinToString("") { text -> text.text }.orEmpty() }

    @Test fun firstAndLastGoThenTheFastSkipPair() = runComposeUiTest {
        val vm = sequence()
        setContent { CompositionLocalProvider(LocalBottomBarLevel provides level) { TransportButtons(vm) } }
        val all = listOf("⏮", "⏪", "◂", "◀", "▶", "▸", "⏩", "⏭")
        val noEnds = all - listOf("⏮", "⏭")
        val noSkips = noEnds - listOf("⏪", "⏩")
        val expected = mapOf(
            BottomBarLevel.FULL to all, BottomBarLevel.COMPACT to all, BottomBarLevel.NO_ENDS to noEnds,
            BottomBarLevel.NO_SKIPS to noSkips, BottomBarLevel.MENUS to noSkips,
        )
        assertEquals(listOf(8, 8, 6, 4, 4), BottomBarLevel.entries.map { expected.getValue(it).size })
        for (l in BottomBarLevel.entries) {
            level = l
            waitForIdle()
            assertEquals(expected.getValue(l), buttons(), "$l")
        }
    }

    @Test fun theTransportIsNoWiderThanTheLevelFunctionSays() = runComposeUiTest {
        val vm = sequence()
        setContent { CompositionLocalProvider(LocalBottomBarLevel provides level) { TransportButtons(vm) } }
        for (l in BottomBarLevel.entries) {
            level = l
            waitForIdle()
            val width = onNodeWithTag("bottom.transport").getUnclippedBoundsInRoot().width
            val used = bottomBarTransportWidth(l)
            assertTrue(width <= used + 0.5.dp && width >= used - 2.dp, "$l: $width, $used")
        }
    }

    /** An app with a sequence open and no dialog: the engine is missing, and its screen is dismissed before the sequence goes up. */
    private fun app(vm: SequenceViewModel): AppViewModel {
        val app = AppViewModel(scope, releaseCheck = { null }, engine = EngineState(scope, resolveBinary = { error("no stard") }))
        runBlocking { withTimeout(10_000) { app.engineDown.first { it != null } } }
        app.dismissEngineDown()
        set(app, "_screen", AppScreen.Sequence(vm))
        return app
    }

    private fun set(owner: Any, name: String, value: Any?) {
        val field = owner.javaClass.getDeclaredField(name).apply { isAccessible = true }
        @Suppress("UNCHECKED_CAST")
        (field.get(owner) as MutableStateFlow<Any?>).value = value
    }

    @Test fun everyKeyAnswersAtEveryLevelAndNoneUnderAModal() = runComposeUiTest {
        val vm = sequence()
        val app = app(vm)
        val focus = FocusRequester()
        setContent {
            Box(Modifier.testTag("host").focusRequester(focus).onKeyEvent { handleGlobalKey(it, app) }.focusable()) {
                CompositionLocalProvider(LocalBottomBarLevel provides level) { TransportButtons(vm) }
            }
        }
        runOnIdle { focus.requestFocus() }
        val skip = vm.fastSkipAmount.value
        val keys = listOf(Key.B to 0, Key.F to FRAMES - 1, Key.Z to 50 - skip, Key.X to 50 + skip)
        for (l in BottomBarLevel.entries) {
            level = l
            for (modal in listOf(false, true)) {
                set(app, "_showSettings", modal)
                for ((key, goesTo) in keys) {
                    vm.setCurrentIndex(50)
                    waitForIdle()
                    onNodeWithTag("host").performKeyInput { pressKey(key) }
                    waitForIdle()
                    assertEquals(if (modal) 50 else goesTo, vm.currentIndex.value, "$l $key modal=$modal")
                }
            }
        }
    }

    private companion object {
        const val FRAMES = 100
    }
}
