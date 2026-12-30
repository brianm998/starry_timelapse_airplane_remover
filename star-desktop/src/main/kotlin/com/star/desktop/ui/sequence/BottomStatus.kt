package com.star.desktop.ui.sequence

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.semantics.text
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.star.desktop.domain.FrameState
import com.star.desktop.domain.SavingCounts
import com.star.desktop.domain.usesOutliers
import com.star.desktop.i18n.localized
import com.star.desktop.ui.components.HoverTip
import com.star.desktop.ui.components.StarSpinner
import com.star.desktop.ui.theme.StarColors

/**
 * The edit view's read-outs under the frame (macOS `BottomRightView`): the saving and loading indicator, what the frame being looked at is
 * doing, and how many of its outlier groups will be removed, kept, undecided or are in the trash. Past [BottomBarLevel.FULL] the state is
 * a dot and the counts are bare numbers, with the words as their tooltips.
 */
@Composable
fun BottomStatus(vm: SequenceViewModel) {
    val current by vm.currentIndex.collectAsState()
    val fvm = remember(current) { vm.frameVMFor(current) }
    val savingStages by vm.savingState.collectAsState()
    val states by vm.frameStates.collectAsState()
    val running by vm.isProcessing.collectAsState()
    val info by fvm.info.collectAsState()
    val loading by fvm.loading.collectAsState()
    val loadingTrash by fvm.loadingTrash.collectAsState()
    val level = LocalBottomBarLevel.current

    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        SavingAndLoadingIndicator(remember(savingStages) { SavingCounts.of(savingStages) }, loading, loadingTrash)

        FrameStateReadout(states[current], bottomBarStateSlotWidth(running))

        // Counts are only the frame's once its outliers have been read; before that they are zeroes that mean nothing.
        // They only apply to frames that use outliers: selective, or automatic with auto-select.
        // Their room is kept either way, so that the row does not move as the frames change.
        Row(Modifier.widthIn(min = bottomBarCountsSlotWidth(level)), horizontalArrangement = Arrangement.spacedBy(BOTTOM_BAR_COUNTS_COLUMN_SPACING)) {
            info?.takeIf { it.outliersLoaded && it.cleanMethod.usesOutliers }?.let { i ->
                Column {
                    Count("ui.n_will_remove", i.numPositiveOutliers, if (i.numPositiveOutliers == 0) StarColors.white else StarColors.red, "status.remove")
                    Count("ui.n_will_keep", i.numNegativeOutliers, if (i.numNegativeOutliers == 0) StarColors.white else StarColors.green, "status.keep")
                }
                Column {
                    if (i.numUndecidedOutliers > 0) Count("ui.n_undecided", i.numUndecidedOutliers, StarColors.orange, "bottom.undecided")
                    if (i.numTrashOutliers > 0) Count("ui.n_in_trash", i.numTrashOutliers, StarColors.yellow, "bottom.trash")
                }
            }
        }
    }
}

/** Says [words] to accessibility and to the tests, whatever is drawn, under [tag]. */
private fun Modifier.says(words: String, tag: String) = clearAndSetSemantics {
    text = AnnotatedString(words)
    testTag = tag
}

/**
 * What the current frame is doing: "frame is ..." on one line in a slot of fixed width at [BottomBarLevel.FULL], a dot in the state's colour
 * when tighter. Either way the whole text is the tooltip.
 */
@Composable
private fun FrameStateReadout(state: com.star.proto.FrameProcessingState?, slot: androidx.compose.ui.unit.Dp) {
    val full = LocalBottomBarLevel.current == BottomBarLevel.FULL
    if (state == null) {
        Spacer(Modifier.width(if (full) slot else BOTTOM_BAR_DOT_SIZE))
        return
    }
    val words = localized("ui.frame_is_state", FrameState.message(state))
    HoverTip(words) {
        if (full) {
            Text(
                words, color = StarColors.stateColor(state), fontSize = BOTTOM_BAR_STATE_SIZE, maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.width(slot).testTag("status.state"),
            )
        } else {
            Box(Modifier.size(BOTTOM_BAR_DOT_SIZE).background(StarColors.stateColor(state), CircleShape).says(words, "status.state"))
        }
    }
}

/**
 * Saving and loading as one item: the number of edited frames on their way to disk beside a small icon, which is a spinner while the frame's
 * outlier views load. The tooltip has a line for each thing going on.
 */
@Composable
private fun SavingAndLoadingIndicator(saving: SavingCounts, loading: Boolean, loadingTrash: Boolean) {
    val slot = bottomBarSavingSlotWidth()
    val total = saving.purgatory + saving.waiting + saving.saving
    val lines = buildList {
        if (saving.purgatory > 0) add(localized("ui.n_frames_in_purgatory", saving.purgatory))
        if (saving.waiting > 0) add(localized("ui.n_frames_waiting_to_save", saving.waiting))
        if (saving.saving > 0) add(localized("ui.saving_n_frames", saving.saving))
        if (loading) add(localized("ui.loading_outlier_views"))
        if (loadingTrash) add(localized("ui.loading_outlier_trash_views"))
    }
    if (lines.isEmpty()) {
        Spacer(Modifier.width(slot))
        return
    }
    val color = if (saving.saving > 0) StarColors.green else if (saving.waiting > 0) StarColors.yellow else StarColors.purple
    val words = lines.joinToString("\n")
    HoverTip(words) {
        Row(
            Modifier.widthIn(min = slot).says(words, "bottom.saving"),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            if (loading || loadingTrash) {
                StarSpinner(Modifier.size(10.dp), color = color, strokeWidth = 1.5.dp)
            } else {
                Text("⤓", color = color, fontSize = BOTTOM_BAR_INDICATOR_SIZE)
            }
            if (total > 0) Text("$total", color = color, fontSize = BOTTOM_BAR_INDICATOR_SIZE, maxLines = 1)
        }
    }
}

/** One of the stacked counts: the words at [BottomBarLevel.FULL], the number alone, with the words as its tooltip, when tighter. */
@Composable
private fun Count(key: String, number: Int, color: Color, tag: String) {
    val words = localized(key, number)
    val full = LocalBottomBarLevel.current == BottomBarLevel.FULL
    val line = @Composable { modifier: Modifier ->
        Text(
            if (full) words else "$number", color = color, fontSize = BOTTOM_BAR_COUNT_SIZE, lineHeight = BOTTOM_BAR_COUNT_LINE_HEIGHT,
            maxLines = 1, modifier = modifier,
        )
    }
    if (full) line(Modifier.testTag(tag)) else HoverTip(words) { line(Modifier.says(words, tag)) }
}
