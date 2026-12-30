package com.star.desktop.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.domain.HorizonSubmissionUploads
import com.star.desktop.i18n.localized
import com.star.desktop.ui.theme.StarColors

internal fun horizonUploadText(state: HorizonSubmissionUploads.State, horizonCount: Int = 1): String = when (state) {
    HorizonSubmissionUploads.State.Preparing ->
        if (horizonCount > 1) localized("ui.horizon_submission.upload.preparing_many", horizonCount)
        else localized("ui.horizon_submission.upload.preparing")
    is HorizonSubmissionUploads.State.Uploading ->
        if (horizonCount > 1) localized("ui.horizon_submission.upload.uploading_many", horizonCount, state.percent)
        else localized("ui.horizon_submission.upload.uploading", state.percent)
    HorizonSubmissionUploads.State.Waiting -> localized("ui.horizon_submission.upload.waiting")
    HorizonSubmissionUploads.State.Finishing -> localized("ui.horizon_submission.upload.finishing")
    is HorizonSubmissionUploads.State.Done ->
        if (horizonCount > 1) localized("ui.horizon_submission.upload.done_many", horizonCount, state.id)
        else localized("ui.horizon_submission.upload.done", state.id)
    is HorizonSubmissionUploads.State.Failed -> localized("ui.horizon_submission.upload.failed", state.reason)
}

/**
 * Progress and, when done, the submission id with a copy button: one card per upload, over the window's lower left (macOS
 * `HorizonUploadIndicatorView`).
 */
@Composable
fun HorizonUploadIndicator(items: List<HorizonSubmissionUploads.Item>, onDismiss: (Long) -> Unit, modifier: Modifier = Modifier) {
    val copyText = rememberCopyText()
    Column(modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        for (item in items) {
            val state = item.state
            Row(
                Modifier.width(340.dp).clip(RoundedCornerShape(8.dp)).background(StarColors.prefsCard)
                    .border(1.dp, StarColors.textSecondary.copy(alpha = 0.4f), RoundedCornerShape(8.dp)).padding(10.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                if (!state.isTerminal) StarSpinner(Modifier.size(16.dp), color = StarColors.accent, strokeWidth = 2.dp)
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    SelectionContainer {
                        Text(horizonUploadText(state, item.horizonCount), color = StarColors.textPrimary, fontSize = 13.sp, modifier = Modifier.testTag("horizon_upload.status"))
                    }
                    if (state is HorizonSubmissionUploads.State.Failed && state.retryable) {
                        Text(localized("ui.horizon_submission.upload.retry_later"), color = StarColors.textSecondary, fontSize = 13.sp)
                    }
                    if (state.isTerminal) {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            if (state is HorizonSubmissionUploads.State.Done) {
                                OutlinedButton(onClick = { copyText(state.id) }, modifier = Modifier.testTag("horizon_upload.copy")) {
                                    Text(localized("ui.horizon_submission.upload.copy"))
                                }
                            }
                            OutlinedButton(onClick = { onDismiss(item.key) }, modifier = Modifier.testTag("horizon_upload.dismiss")) {
                                Text(localized("ui.dismiss"))
                            }
                        }
                    }
                }
            }
        }
    }
}
