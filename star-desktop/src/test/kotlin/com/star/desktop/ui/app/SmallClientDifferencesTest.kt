package com.star.desktop.ui.app

import androidx.compose.ui.input.key.Key
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.runComposeUiTest
import com.star.desktop.domain.DownloadVideoModel
import com.star.desktop.domain.SettingsEdit
import com.star.desktop.ui.dialogs.DownloadVideoDialog
import com.star.desktop.ui.dialogs.MEMORY_FIELDS
import com.star.desktop.ui.dialogs.proposedConfig
import com.star.desktop.ui.sequence.edit.FakeFrameDaemon
import com.star.proto.BoundingBox
import com.star.proto.CleanMethod
import com.star.proto.Config
import com.star.proto.DetectionType
import com.star.proto.DownloadVideoProgress
import com.star.proto.OutlierGroup
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.flow.flow
import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** #4562: small differences between the two clients, on this one's side (the help folder is `HelpDialogTest`, the recents `LocalPreferencesTest`). */
@OptIn(ExperimentalTestApi::class)
class SmallClientDifferencesTest {
    private fun source(path: String) =
        listOf(File("src/main/kotlin/com/star/desktop/$path"), File("star-desktop/src/main/kotlin/com/star/desktop/$path")).first { it.isFile }.readText()

    // ---- Load Video from URL ----

    @Test fun returnDownloadsOnlyWithALinkAndNoDownloadGoingAndEscCancels() = runComposeUiTest {
        val starts = AtomicInteger()
        var closed = 0
        val model = DownloadVideoModel(CoroutineScope(Dispatchers.Unconfined), "/tmp/videos", { _, _ ->
            starts.incrementAndGet()
            flow<DownloadVideoProgress> { awaitCancellation() }
        }, {})
        setContent { DownloadVideoDialog(model) { closed++ } }
        waitForIdle()
        fun press(key: Key) { onRoot().performKeyInput { pressKey(key) }; waitForIdle() }

        press(Key.Enter)
        assertEquals(0, starts.get(), "an empty link")
        model.setUrl("https://example.com/sky.mp4")
        press(Key.Enter)
        assertEquals(1, starts.get())
        press(Key.Enter)
        assertEquals(1, starts.get(), "a download is going")
        press(Key.Escape)
        assertEquals(1, closed)
        model.cancel()
    }

    // ---- memory budget ----

    private fun edit(profile: String) = SettingsEdit(true, false, CleanMethod.CLEAN_SELECTIVE, false, profile) { false }

    @Test fun theMemoryBudgetIsShownAndSentUnderCustomOnly() {
        val budget = MEMORY_FIELDS.single { it.label == "Memory budget" }
        assertTrue(budget.visible(edit("custom")))
        val applied = Config.newBuilder().setMaxMatMemoryFraction(0.85).build()
        fun sent(profile: String) = proposedConfig(
            applied, CleanMethod.CLEAN_SELECTIVE, DetectionType.DETECTION_STRONG, true, false, 1, profile, edit(profile),
            emptyMap(), mapOf("Memory budget" to "0.5"), 1,
        ).hasMaxMatMemoryFraction()
        assertTrue(sent("custom"))
        for (profile in listOf("full", "balanced", "light")) {
            assertFalse(budget.visible(edit(profile)), profile)
            assertFalse(sent(profile), profile)
        }
        assertTrue(MEMORY_FIELDS.filter { it !== budget }.all { it.visible(edit("full")) })
    }

    // ---- menu ----

    @Test fun theToolsAreOffOnAFrameWithoutOutliers() {
        assertTrue(MenuState(hasSession = true).canUseTools)
        assertFalse(MenuState(hasSession = true, frameUsesOutliers = false).canUseTools)
        assertTrue(MenuState(hasSession = true, frameUsesOutliers = false).hotkeys, "only the tools")
        assertFalse(MenuState(hasSession = true, paintingHorizon = true).canUseTools)
        assertTrue("Item(t.displayName, enabled = state.canUseTools" in source("ui/app/StarMenuBar.kt"))
    }

    @Test fun decisionTreeAllShowsDOnTheMenuAndTheKeyHandlerLeavesItToIt() {
        val item = source("ui/app/StarMenuBar.kt").lines().first { "ui.decision_tree_all\"" in it }
        assertTrue("shortcut = KeyShortcut(Key.D)" in item, item)
        assertFalse(Regex("""Key\.D\b""").containsMatchIn(source("ui/app/KeyHandling.kt")), "one press would act twice")
    }

    // ---- frame opacity ----

    @Test fun frameOpacityDimsEveryFrame() {
        val view = source("ui/sequence/edit/FrameEditView.kt")
        assertTrue("if (frameOpacity < 1f) {" in view)
        assertFalse("usesOutliers && frameOpacity" in view)
    }

    // ---- Information box ----

    private fun trashed(id: Int, min: Int) = OutlierGroup.newBuilder().setId(id).setSize(9)
        .setBounds(BoundingBox.newBuilder().setMinX(min).setMinY(min).setMaxX(min + 2).setMaxY(min + 2)).build()

    @Test fun anInformationBoxListsTheTrashWhileItIsShowing() = runComposeUiTest {
        FakeFrameDaemon().use { daemon ->
            daemon.releaseLabels.countDown()
            daemon.trash = listOf(trashed(2, 45), trashed(3, 90)) // the second is outside the box
            val vm = daemon.sequence(frameCount = 1)
            val frame = vm.frameVMFor(0)
            frame.load()
            waitUntil(timeoutMillis = 5_000) { frame.groups.value.isNotEmpty() }

            vm.showInfoInBox(frame, 30f, 30f, 70f, 70f, includingTrash = false)
            assertEquals(listOf(1), vm.infoRows.value?.groupIds)

            vm.showInfoInBox(frame, 30f, 30f, 70f, 70f, includingTrash = true)
            waitUntil(timeoutMillis = 5_000) { vm.infoRows.value?.groupIds?.size == 2 }
            assertEquals(listOf(1, 2), vm.infoRows.value?.groupIds)
            assertEquals(listOf(2), vm.infoRows.value?.trashed?.map { it.id })
        }
    }
}
