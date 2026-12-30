package com.star.desktop.ui.sequence

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.requiredWidth
import androidx.compose.foundation.layout.wrapContentSize
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.runComposeUiTest
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpRect
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.height
import androidx.compose.ui.unit.width
import com.star.desktop.data.ExportRepository
import com.star.desktop.data.FrameRepository
import com.star.desktop.data.HorizonRepository
import com.star.desktop.data.ImageCache
import com.star.desktop.data.OutlierRepository
import com.star.desktop.data.ProcessingRepository
import com.star.desktop.domain.InteractionMode
import com.star.desktop.domain.SavingCounts
import com.star.desktop.engine.StarClient
import com.star.desktop.engine.StdioConnection
import com.star.desktop.i18n.Strings
import com.star.desktop.ui.app.AppViewModel
import com.star.proto.CleanMethod
import com.star.proto.FrameInfo
import com.star.proto.FrameProcessingState
import com.star.proto.FrameSavingEvent
import com.star.proto.FrameStateEvent
import com.star.proto.ProgressEvent
import com.star.proto.SessionInfo
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import java.io.PipedInputStream
import java.io.PipedOutputStream
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * The bar's status read-outs fit its one row at every level: short outlier count columns or coloured numbers, "frame is ..." or a dot, one
 * saving and loading indicator, and a run's Stop (the gui's `BottomBarStatusTests`).
 */
@OptIn(ExperimentalTestApi::class)
class BottomBarStatusTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    // A daemon that never answers, so that a frame's load stays in flight.
    private val toDaemon = PipedOutputStream()
    private val daemonIn = PipedInputStream(toDaemon, 1 shl 16)
    private val fromDaemon = PipedOutputStream()
    private val conn = StdioConnection(PipedInputStream(fromDaemon, 1 shl 16), toDaemon, scope)

    private val home = java.nio.file.Files.createTempDirectory("star-bottom-status").toFile()
    private val realHome = System.getProperty("user.home")
    private val realStard = System.getProperty("star.stard.path")
    private val realLanguage = Strings.languageOverride

    @BeforeTest fun setUp() {
        System.setProperty("user.home", home.absolutePath)
        val stard = java.io.File(home, "stard").apply { createNewFile(); setExecutable(true) }
        System.setProperty("star.stard.path", stard.absolutePath)
        conn.start()
        Strings.setOverride("en")
    }

    @AfterTest fun tearDown() {
        conn.close()
        scope.cancel()
        val _ = runCatching { toDaemon.close() }
        val _ = runCatching { fromDaemon.close() }
        val _ = runCatching { daemonIn.close() }
        Strings.setOverride(realLanguage)
        System.setProperty("user.home", realHome)
        if (realStard == null) System.clearProperty("star.stard.path") else System.setProperty("star.stard.path", realStard)
        home.deleteRecursively()
    }

    /** A sequence with everything the status area can show at once: all four counts, saving, loading and a run. */
    private fun model(mode: InteractionMode): SequenceViewModel {
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(100).setImageWidth(100).setImageHeight(100).build()
        val processing = ProcessingRepository(scope) { null }
        val vm = SequenceViewModel(
            scope, info, FrameRepository { StarClient(conn) }, processing, OutlierRepository { StarClient(conn) }, ImageCache(),
            ExportRepository { null }, HorizonRepository { null },
        )
        vm.setMode(mode)
        runBlocking { processing.startClaimedRun { true } }
        processing.fold(
            ProgressEvent.newBuilder()
                .setFrameState(FrameStateEvent.newBuilder().setFrameIndex(0).setState(FrameProcessingState.FPS_READY_FOR_INTER_FRAME)).build(),
        )
        listOf(SavingCounts.IN_PURGATORY, SavingCounts.SAVE_PENDING, SavingCounts.SAVING).forEachIndexed { i, stage ->
            processing.fold(ProgressEvent.newBuilder().setFrameSavingState(FrameSavingEvent.newBuilder().setFrameIndex(i).setNewState(stage)).build())
        }
        val frame = vm.frameVMFor(0)
        val _ = frame.load()
        frame.applyInfo(
            FrameInfo.newBuilder().setOutliersLoaded(true).setCleanMethod(CleanMethod.CLEAN_SELECTIVE).setNumPositiveOutliers(9999)
                .setNumNegativeOutliers(9999).setNumUndecidedOutliers(9999).setNumTrashOutliers(9999).build(),
        )
        return vm
    }

    private var width by mutableStateOf(2000.dp)
    private var needed: Map<BottomBarLevel, Dp> = emptyMap()

    private fun ComposeUiTest.show(vm: SequenceViewModel) {
        val app = AppViewModel(scope, releaseCheck = { null })
        setContent {
            val content = bottomBarContent(vm)
            needed = BottomBarLevel.entries.associateWith { bottomBarWidth(content, it) }
            Box(Modifier.wrapContentSize(Alignment.TopStart, unbounded = true)) {
                BottomControls(app, vm, Modifier.requiredWidth(width))
            }
        }
        waitForIdle()
    }

    /** Make the bar exactly as wide as [level] needs: its own padding is 12 on each side. */
    private fun ComposeUiTest.atLevel(level: BottomBarLevel) {
        width = needed.getValue(level) + 24.dp + 0.5.dp
        waitForIdle()
    }

    private fun ComposeUiTest.bounds(tag: String): DpRect = onNodeWithTag(tag, useUnmergedTree = true).getUnclippedBoundsInRoot()

    private fun ComposeUiTest.says(tag: String): String =
        onNodeWithTag(tag, useUnmergedTree = true).fetchSemanticsNode().config.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text }.orEmpty()

    private val levels = listOf(BottomBarLevel.FULL, BottomBarLevel.COMPACT, BottomBarLevel.MENUS)

    private fun ComposeUiTest.at(level: BottomBarLevel) {
        if (level == BottomBarLevel.MENUS) {
            width = 500.dp
            waitForIdle()
        } else {
            atLevel(level)
        }
    }

    @Test fun everythingAtOnceFitsTheRowInTwoLines() = runComposeUiTest {
        show(model(InteractionMode.EDIT))
        for (level in levels) {
            at(level)
            val bar = bounds("bottom.bar")
            assertTrue(abs(bar.height - BOTTOM_BAR_HEIGHT) <= 1.dp, "$level: $bar")
            val tags = listOf(
                "status.remove", "status.keep", "bottom.undecided", "bottom.trash", "bottom.saving", "status.state", "processing.stop_or_resume",
            )
            for (tag in tags) {
                val b = bounds(tag)
                assertTrue(b.top >= bar.top - 0.5.dp && b.bottom <= bar.bottom + 0.5.dp && b.height > 0.dp, "$level $tag: $b in $bar")
            }
            // two columns of two
            val remove = bounds("status.remove")
            val keep = bounds("status.keep")
            val undecided = bounds("bottom.undecided")
            val trash = bounds("bottom.trash")
            assertTrue(remove.bottom <= keep.top + 0.5.dp && undecided.bottom <= trash.top + 0.5.dp, "$level")
            assertTrue(abs(remove.top - undecided.top) <= 0.5.dp && abs(keep.top - trash.top) <= 0.5.dp, "$level")
            assertTrue(maxOf(remove.right, keep.right) <= undecided.left, "$level")
        }
    }

    @Test fun theStatusReadsItsFullWordingAtEveryLevel() = runComposeUiTest {
        show(model(InteractionMode.EDIT))
        for (level in levels) {
            at(level)
            assertEquals("9999 will remove", says("status.remove"), "$level")
            assertEquals("9999 will keep", says("status.keep"), "$level")
            assertEquals("frame is ready for inter frame processing", says("status.state"), "$level")
            assertEquals("0 frames processing", says("bottom.running"), "$level")
            val saving = says("bottom.saving")
            for (line in listOf("1 frames in purgatory", "1 frames waiting to save", "saving 1 frames", "loading outlier views")) {
                assertTrue(line in saving.split("\n"), "$level: $saving")
            }
        }
    }

    @Test fun stopIsThereAtEveryLevelInEveryMode() {
        for (mode in InteractionMode.entries) {
            runComposeUiTest {
                width = 2000.dp
                show(model(mode))
                for (level in levels) {
                    at(level)
                    val bar = bounds("bottom.bar")
                    val stop = bounds("processing.stop_or_resume")
                    assertTrue(stop.width > 10.dp && stop.top >= bar.top && stop.bottom <= bar.bottom, "$mode $level: $stop in $bar")
                }
            }
        }
    }

    @Test fun theRowIsNoWiderThanTheLevelSaysInEveryLanguage() {
        assertEquals(22, Strings.languages.size)
        for (mode in InteractionMode.entries) {
            runComposeUiTest {
                width = 2000.dp
                show(model(mode))
                for (language in Strings.languages) {
                    Strings.setOverride(language.code)
                    waitForIdle()
                    for (level in listOf(BottomBarLevel.FULL, BottomBarLevel.COMPACT)) {
                        atLevel(level)
                        val parts = listOf("bottom.left", "bottom.transport", "bottom.right").map { bounds(it).width }.filter { it > 0.dp }
                        val row = parts.fold(0.dp) { a, b -> a + b } + BOTTOM_BAR_GAP * (parts.size - 1)
                        assertTrue(row <= needed.getValue(level) + 0.5.dp, "${language.code} $mode $level: $row > ${needed.getValue(level)} $parts")
                    }
                }
            }
        }
    }

    private fun abs(d: Dp): Dp = if (d < 0.dp) -d else d
}
