package com.star.desktop.ui.sequence

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.semantics.text
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.domain.FrameState
import com.star.desktop.domain.InteractionMode
import com.star.desktop.i18n.localized
import com.star.desktop.ui.components.HoverTip
import com.star.desktop.ui.theme.StarColors
import com.star.desktop.ui.components.StarSpinner

/**
 * The number "N frames processing" says: the operations running now, over every step of the run, as the gui's `numberOfFramesProcessingNow`
 * counts them (Q14). The desktop counted the frames whose state was a working one, which is not the same number: a frame between two
 * operations is not running anything, and one operation (a static camera's merged horizon) can serve every frame.
 */
internal fun operationsRunning(report: com.star.proto.StepProgress?): Int = report?.stepsList?.sumOf { it.running } ?: 0

/**
 * What is going on, while a run is (macOS `BottomRightView`): a spinner, how much is left, and a red Stop, which is a blue Resume while the run
 * is paused. In every mode: edit counts the frames being worked on now, scrub and grid the frames still to do. It shows nothing when nothing
 * is running.
 */
@Composable
fun ProcessingStatus(vm: SequenceViewModel, mode: InteractionMode) {
    val processing by vm.isProcessing.collectAsState()
    if (!processing) return
    val states by vm.frameStates.collectAsState()
    val report by vm.stepProgress.collectAsState()
    val paused by vm.isPaused.collectAsState()
    val editing = mode == InteractionMode.EDIT
    val remaining = (vm.frameCount - states.values.count(FrameState::isComplete)).coerceAtLeast(0)
    val number = if (editing) operationsRunning(report) else remaining
    val words = if (editing) {
        localized("ui.n_frames_processing", operationsRunning(report))
    } else {
        localized("ui.processing_n_more_frames", remaining)
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        StarSpinner(Modifier.size(16.dp), color = StarColors.white, strokeWidth = 2.dp)
        // Past `FULL` only the number, with the words as its tooltip; Stop is never dropped.
        if (LocalBottomBarLevel.current == BottomBarLevel.FULL) {
            Text(words, color = StarColors.white, fontSize = 12.sp, modifier = Modifier.testTag("bottom.running"))
        } else {
            HoverTip(words) {
                Text(
                    "$number", color = StarColors.white, fontSize = 12.sp,
                    modifier = Modifier.clearAndSetSemantics {
                        this.text = AnnotatedString(words)
                        this.testTag = "bottom.running"
                    },
                )
            }
        }
        HoverTip(localized(if (paused) "ui.resume_processing_help" else "ui.cancel_all_pending_processing_operations")) {
            Text(
                localized(if (paused) "ui.resume" else "ui.stop"),
                color = Color.White,
                fontSize = 12.sp,
                modifier = Modifier
                    .testTag("processing.stop_or_resume")
                    .clip(RoundedCornerShape(6.dp))
                    .background(if (paused) StarColors.accent else Color.Red.copy(alpha = 0.8f))
                    .clickable { if (paused) vm.resumeProcessing() else vm.cancelProcessing() }
                    .padding(horizontal = 8.dp, vertical = 4.dp),
            )
        }
    }
}
