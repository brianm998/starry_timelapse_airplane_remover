package com.star.desktop.ui.dialogs

import androidx.compose.foundation.layout.width
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.runComposeUiTest
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.dp
import com.star.desktop.data.ExportRepository
import com.star.desktop.data.FrameRepository
import com.star.desktop.data.HorizonRepository
import com.star.desktop.data.ImageCache
import com.star.desktop.data.OutlierRepository
import com.star.desktop.data.ProcessingRepository
import com.star.desktop.ui.sequence.SequenceViewModel
import com.star.proto.SessionInfo
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * The processing dialog's gear, right of Preview (macOS `ProcessingModalSettingsGearTests`). `AppViewModel` cannot be built in a test, so the
 * footer is driven by itself and the wiring to the settings is read from the sources.
 */
@OptIn(ExperimentalTestApi::class)
class ProcessingModalSettingsGearTest {
    private fun source(path: String) = listOf(File("src/main/kotlin/com/star/desktop/$path"), File("star-desktop/src/main/kotlin/com/star/desktop/$path")).first { it.isFile }.readText().replace("\r\n", "\n")

    @Test fun theGearIsRightOfPreviewAndOpensTheSettings() = runComposeUiTest {
        var previews = 0
        var settings = 0
        setContent { PreviewFooter({ previews++ }, { settings++ }, Modifier.width(400.dp)) }
        val gear = onNodeWithTag("processing.settings", useUnmergedTree = true)
        val preview = onNodeWithTag("processing.previewButton", useUnmergedTree = true)
        assertTrue(gear.getBoundsInRoot().left >= preview.getBoundsInRoot().right, "the gear is not right of Preview")
        gear.assertHasClickAction().performClick()
        waitForIdle()
        assertEquals(1, settings)
        assertEquals(0, previews)
    }

    @Test fun theModalsGearOpensTheSettingsWhichAreDrawnAboveIt() {
        assertTrue("PreviewFooter(svm::dismissProcessingModal, app::openSettings, " in source("ui/dialogs/ProcessingModal.kt"))
        val app = source("ui/app/StarApp.kt")
        val modal = app.indexOf("ui.dialogs.ProcessingModal(vm, sequenceVm)")
        val settings = app.indexOf("ui.dialogs.ProcessingSettingsDialog(vm)")
        assertTrue(modal >= 0 && settings > modal, "the settings are drawn under the processing screen")
    }

    @Test fun returnUnderTheSettingsDoesNotHideTheProcessingScreen() {
        var previews = 0
        processingModalDefaultAction(settingsUp = true) { previews++ }
        assertEquals(0, previews)
        processingModalDefaultAction(settingsUp = false) { previews++ }
        assertEquals(1, previews)
    }

    /** Opening and closing the settings touches nothing of the run's: the processing screen is still up behind them, and so after them. */
    @Test fun theProcessingScreenStaysUpWhileTheRunGoesOn() {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val processing = ProcessingRepository(scope) { null }
            val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(5).setImageWidth(100).setImageHeight(100).build()
            val vm = SequenceViewModel(
                scope, info, FrameRepository { null }, processing, OutlierRepository { null },
                ImageCache(), ExportRepository { null }, HorizonRepository { null },
            )
            runBlocking {
                processing.startClaimedRun { true }
                withTimeout(10_000) { vm.showProcessingModal.first { it } }
                processingModalDefaultAction(settingsUp = true, vm::dismissProcessingModal)
                assertTrue(vm.isProcessing.value)
                assertTrue(vm.showProcessingModal.value)
            }
        } finally {
            scope.cancel()
        }
    }
}
