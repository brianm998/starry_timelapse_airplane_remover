package com.star.desktop.ui.dialogs

import java.io.File
import kotlin.test.Test
import kotlin.test.assertTrue

/**
 * The reopen panel's Settings button (macOS `SequenceProgressSettingsWiringTests`). `AppViewModel` cannot be built in a test (see
 * `MainWindowCloseTest`), so the wiring is read from the sources; the footer's order is pinned on `ReopenVerdict.footer` in `ReopenVerdictTest`.
 */
class SequenceProgressDialogTest {
    private fun source(path: String) = listOf(File("src/main/kotlin/com/star/desktop/$path"), File("star-desktop/src/main/kotlin/com/star/desktop/$path")).first { it.isFile }.readText().replace("\r\n", "\n") // a Windows checkout has CRLF, and the needles below span lines

    @Test fun settingsClosesThePanelEntersEditModeAndOpensTheSettings() {
        val body = source("ui/app/AppViewModel.kt").substringAfter("fun openSettingsForOpenedSequence() {").substringBefore("}")
        val close = body.indexOf("closeSequenceProgress()")
        val edit = body.indexOf("setMode(com.star.desktop.domain.InteractionMode.EDIT)")
        val settings = body.indexOf("openSettings()")
        assertTrue(close >= 0 && edit > close && settings > edit, "not close, then edit mode, then the settings: $body")
    }

    @Test fun theRenderCheckboxIsShownWithProcessingLeftToDo() {
        val dialog = source("ui/dialogs/SequenceProgressDialog.kt")
        assertTrue("if (!verdict.rendersVideo && !cleaned) RenderWhenFinishedCheckbox(app)" in dialog, "not only beside Start/Finish Processing")
        val box = dialog.substringAfter("private fun RenderWhenFinishedCheckbox(")
        assertTrue("ResumedRun.rendersWhenFinished(session?.config)" in box, "not ticked from the config")
        assertTrue("onValueChange = app::setRenderVideoWhenProcessingFinishes" in box, "toggling is not kept")
        assertTrue("localized(\"ui.render_video_when_processing_finishes\")" in box)
        assertTrue("localized(\"ui.render_video_when_processing_finishes_help\")" in box)
        val set = source("ui/app/AppViewModel.kt").substringAfter("fun setRenderVideoWhenProcessingFinishes(render: Boolean) {").substringBefore("\n    }\n")
        assertTrue("writeToConfig { RenderAnswer.answered(it, render, null) }" in set, "the config is not written: $set")
    }

    @Test fun theFooterIsBuiltFromTheVerdictWithSettingsTagged() {
        val dialog = source("ui/dialogs/SequenceProgressDialog.kt")
        assertTrue("else verdict.footer)" in dialog, "the footer is not built from the verdict's footer")
        val settings = dialog.substringAfter("SequenceProgressButton.SETTINGS ->").substringBefore("SequenceProgressButton.ACTION ->")
        assertTrue("onClick = app::openSettingsForOpenedSequence" in settings, "Settings does not open the settings")
        assertTrue("testTag(button.testTag!!)" in settings, "Settings is not tagged sequenceprogress.settings")
        assertTrue("localized(\"ui.settings\")" in settings)
    }

    // ---- deleting the intermediate files after a render (A1), and a sequence that was cleaned up (A2) ----

    @Test fun aSuccessfulRenderOffersToDeleteUnlessAskedNotTo() {
        val app = source("ui/app/AppViewModel.kt")
        val render = app.substringAfter("fun startRender(").substringBefore("fun cancelRender()")
        assertTrue("offerCleanup(path, missing)" in render, "the prompt does not follow a render that wrote its video")
        val offer = app.substringAfter("private fun offerCleanup(").substringBefore("/** The prompt's Keep. */")
        assertTrue("CleanupPrompt.mayFollow(missingFrames, prefs.skipCleanupPromptAfterRender)" in offer, "a video with frames left out must ask nothing")
        assertTrue("prefs.skipCleanupPromptAfterRender" in offer, "\"Don't ask me again\" is not honoured")
        assertTrue("sessions.cleanupEstimate(videoPath)" in offer, "the size comes from the daemon's estimate")
        assertTrue("CleanupPrompt.of(videoPath, estimate)" in offer, "the prompt does not carry the estimate")
    }

    @Test fun deleteRunsTheDaemonsCleanupAndClosingTheRenderDialogClosesTheSequence() {
        val app = source("ui/app/AppViewModel.kt")
        val delete = app.substringAfter("fun deleteIntermediateData(").substringBefore("// ---- a sequence whose frames were deleted")
        assertTrue("sessions.cleanupRun(prompt.videoPath)" in delete, "Delete does not run Cleanup.Run")
        assertTrue("unloadSession()" !in delete && "showCleanedUpPanel" !in delete, "Delete must leave the render dialog up, and put no panel up")
        assertTrue("_cleanupInProgress.value = true" in delete && "_cleanedUpAfterRender.value = true" in delete)
        val close = app.substringAfter("fun closeRenderVideo(").substringBefore("// ---- the render itself")
        assertTrue("unloadSession()" in close, "closing the dialog after a Delete leaves the sequence open over files that are gone")
        assertTrue(close.indexOf("unloadSession()") < close.indexOf("revealVideo(revealAfter)"), "the reveal must follow the close")
        val keep = app.substringAfter("fun keepIntermediateData(").substringBefore("fun deleteIntermediateData(")
        assertTrue("prefs.setSkipCleanupPrompt(true)" in keep && "_cleanupPrompt.value = null" in keep)
        assertTrue("cleanupRun" !in keep, "Keep must not delete")
    }

    @Test fun aConfigIsInspectedBeforeItIsOpened() {
        val open = source("ui/app/AppViewModel.kt").substringAfter("fun openConfig(path: String, thenProcess: Boolean = false) {").substringBefore("fun restartAbandonedRun")
        val inspect = open.indexOf("showCleanedUpPanel(path)")
        val launch = open.indexOf("launchOpen(")
        assertTrue(inspect in 0 until launch, "the daemon would fail on the missing frames folder before the panel is shown: $open")
    }

    @Test fun theCleanedUpPanelOffersOnlyWhatWorks() {
        val dialog = source("ui/dialogs/SequenceProgressDialog.kt")
        assertTrue("verdict.footerWhenCleaned(cleanedUp?.canImportAgain == true)" in dialog, "the video's buttons are not tied to the video being there")
        assertTrue("if (!verdict.rendersVideo && !cleaned) RenderWhenFinishedCheckbox(app)" in dialog, "a checkbox about a run on a sequence that cannot be run")
        assertTrue("app::revealCleanedUpVideo" in dialog && "app::reimportCleanedUpVideo" in dialog)
        val star = source("ui/app/StarApp.kt")
        assertTrue("SequenceProgressDialog(vm, it.progress, it)" in star, "the cleaned-up panel is not shown")
        assertTrue("DeleteIntermediateDialog(vm, it)" in star, "the prompt is not shown")
    }

    @Test fun theFeaturesThatNeedWorkingFilesAreGatedInTheViewModelAndTheMenu() {
        val seq = source("ui/sequence/SequenceViewModel.kt")
        for (feature in com.star.desktop.domain.WorkingFilesFeature.values()) {
            assertTrue("WorkingFilesFeature.${feature.name}" in seq || "WorkingFilesFeature.${feature.name}" in source("ui/app/AppViewModel.kt"),
                "$feature is not gated anywhere")
        }
        assertTrue("canOpenWorkingFileWindows" in source("ui/app/StarMenuBar.kt"), "the Window menu's outlier and alignment items are not gated")
    }
}
