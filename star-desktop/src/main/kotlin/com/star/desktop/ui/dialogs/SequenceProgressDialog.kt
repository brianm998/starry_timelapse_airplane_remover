package com.star.desktop.ui.dialogs

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.domain.ReopenVerdict
import com.star.desktop.domain.ResumedRun
import com.star.desktop.domain.SequenceProgressButton
import com.star.desktop.domain.StepRow
import com.star.desktop.i18n.localized
import com.star.desktop.ui.components.ArtImage
import com.star.desktop.ui.app.AppViewModel
import com.star.desktop.ui.components.HoverTip
import com.star.desktop.ui.components.defaultAction
import com.star.desktop.ui.theme.StarColors
import com.star.desktop.ui.theme.StarShapes
import com.star.proto.SequenceProgress

/**
 * What is put up when a sequence is reopened from its config (macOS `SequenceProgressPanel`): which sequence it is, how far the last run got
 * (a verdict, "N / M frames complete", and one bar per step surveyed from the disk), and the one thing left to do about it: render the video if
 * every frame is written, start or finish the processing if not. Like the macOS panel it is modal (a click outside does nothing) and
 * Return takes the action.
 */
@Composable
fun SequenceProgressDialog(app: AppViewModel, progress: SequenceProgress, cleanedUp: com.star.desktop.domain.CleanedUpSequence? = null) {
    val verdict = ReopenVerdict.of(progress)
    val cleaned = verdict == ReopenVerdict.CLEANED
    val onClose = if (cleaned) app::closeCleanedUp else app::closeSequenceProgress
    val action = if (cleaned) ({}) else if (verdict.rendersVideo) app::renderVideoForOpenedSequence else app::finishProcessingOpenedSequence

    Box(
        Modifier
            .fillMaxSize()
            .background(StarColors.scrim)
            .defaultAction(action, onEscape = onClose)
            .clickable(enabled = false) {},
        contentAlignment = Alignment.Center,
    ) {
        Column(
            Modifier
                .widthIn(min = 480.dp, max = 640.dp)
                .padding(20.dp)
                .clip(StarShapes.card)
                .background(StarColors.prefsCard),
        ) {
            // Which sequence this is, then how far it got: two pairs, so the caption under each line reads as belonging to it.
            Row(Modifier.fillMaxWidth().padding(20.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                ArtImage(verdict.art, fitting = 64)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(localized("ui.where_this_sequence_left_off"), color = StarColors.white, fontSize = 18.sp)
                        // The sequence's own name, because Open Recent is a list of paths and it is entirely possible to have opened the wrong one.
                        Text(progress.sequenceName, color = StarColors.textSecondary, fontSize = 11.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(
                            localized(verdict.statusKey),
                            color = if (verdict == ReopenVerdict.COMPLETE) StarColors.green else StarColors.white, fontSize = 13.sp,
                        )
                        if (!cleaned) {
                            Text(
                                localized("progress.frames_complete", progress.framesComplete, progress.frameCount),
                                color = StarColors.textSecondary, fontSize = 11.sp,
                            )
                        }
                    }
                }
            }
            HorizontalDivider(color = StarColors.cellDefault)

            Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (cleaned) {
                    // Nothing to count: the frames and the working files are gone, so say what is left and what can still be done.
                    Text(localized(verdict.actionHelpKey), color = StarColors.textSecondary, fontSize = 13.sp)
                    if (cleanedUp != null && !cleanedUp.canImportAgain) {
                        Text(localized("ui.the_original_video_is_missing"), color = StarColors.textSecondary, fontSize = 13.sp)
                    }
                } else {
                    // The working files were deleted after a render but the frames are there: say so, since the counts below are of files that are gone on purpose.
                    if (progress.intermediateDataDeleted) {
                        Text(localized("ui.working_files_deleted_after_rendering"), color = StarColors.textSecondary, fontSize = 13.sp, modifier = Modifier.testTag("sequenceprogress.workingfilesgone"))
                    }
                    StepsView(StepRow.of(progress.stepsList), hasReport = true)
                }
            }

            HorizontalDivider(color = StarColors.cellDefault)
            if (!verdict.rendersVideo && !cleaned) RenderWhenFinishedCheckbox(app)
            Row(Modifier.fillMaxWidth().padding(20.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                for (button in if (cleaned) verdict.footerWhenCleaned(cleanedUp?.canImportAgain == true) else verdict.footer) {
                    when (button) {
                        SequenceProgressButton.CLOSE -> {
                            HoverTip(localized("ui.close_this_and_go_to_the_frames")) {
                                OutlinedButton(onClick = onClose, modifier = Modifier.testTag(button.testTag!!)) { Text(localized("ui.close")) }
                            }
                            Box(Modifier.weight(1f))
                        }
                        // A plain button: Return stays with the action to its right.
                        SequenceProgressButton.SETTINGS -> HoverTip(localized("ui.processing_settings")) {
                            OutlinedButton(onClick = app::openSettingsForOpenedSequence, modifier = Modifier.testTag(button.testTag!!)) { Text(localized("ui.settings")) }
                        }
                        SequenceProgressButton.REVEAL_VIDEO -> OutlinedButton(onClick = app::revealCleanedUpVideo, modifier = Modifier.testTag(button.testTag!!)) { Text(localized("ui.reveal_video")) }
                        SequenceProgressButton.REIMPORT_VIDEO -> Button(
                            onClick = app::reimportCleanedUpVideo, modifier = Modifier.testTag(button.testTag!!),
                            colors = ButtonDefaults.buttonColors(containerColor = StarColors.accent),
                        ) { Text(localized("ui.import_video_again"), fontWeight = FontWeight.SemiBold) }
                        SequenceProgressButton.ACTION -> HoverTip(localized(verdict.actionHelpKey)) {
                            Button(onClick = action, colors = ButtonDefaults.buttonColors(containerColor = StarColors.accent)) {
                                Text(localized(verdict.actionKey), fontWeight = FontWeight.SemiBold)
                            }
                        }
                    }
                }
            }
        }
    }
}

/** "Render video when processing finishes" (macOS `renderWhenFinishedToggle`), shown while there is processing left to do. */
@Composable
private fun RenderWhenFinishedCheckbox(app: AppViewModel) {
    val session by app.sessions.session.collectAsState()
    val checked = ResumedRun.rendersWhenFinished(session?.config)
    Row(Modifier.fillMaxWidth().padding(start = 20.dp, top = 12.dp, end = 20.dp), horizontalArrangement = Arrangement.End) {
        HoverTip(localized("ui.render_video_when_processing_finishes_help")) {
            Row(
                Modifier.toggleable(value = checked, role = Role.Checkbox, onValueChange = app::setRenderVideoWhenProcessingFinishes),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Checkbox(checked = checked, onCheckedChange = null)
                Text(localized("ui.render_video_when_processing_finishes"), color = StarColors.white, fontSize = 13.sp)
            }
        }
    }
}
