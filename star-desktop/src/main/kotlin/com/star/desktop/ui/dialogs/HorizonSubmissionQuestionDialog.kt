package com.star.desktop.ui.dialogs

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.i18n.localized
import com.star.desktop.ui.theme.StarColors
import com.star.desktop.util.OpenUrl

/** The privacy text the horizon submission preference links to (macOS `HorizonSubmissionPreference.privacyURL`). */
internal const val HORIZON_PRIVACY_URL = "$STAR_SOURCE_URL/blob/develop/PRIVACY.md"

/**
 * The one-time "Help improve horizon detection?" question (macOS `HorizonSubmissionQuestionView`). Never is the default, and what Return and
 * Esc answer, so a stray key never opts in; a click outside does nothing.
 */
@Composable
fun HorizonSubmissionQuestionDialog(onAnswer: (ask: Boolean) -> Unit, onOpenPrivacy: (String) -> Unit = { OpenUrl.browse(it) }) {
    PromptCard(onScrimClick = null, onDefaultAction = { onAnswer(false) }, onEscape = { onAnswer(false) }) {
        Text(localized("ui.horizon_submission.question"), color = StarColors.textPrimary, fontWeight = FontWeight.SemiBold, fontSize = 18.sp)
        Text(localized("ui.horizon_submission.explanation"), color = StarColors.textPrimary, fontSize = 13.sp)
        Text(localized("ui.horizon_submission.change_later"), color = StarColors.textSecondary, fontSize = 13.sp)
        Text(
            localized("ui.horizon_submission.privacy"), color = StarColors.accent, fontSize = 13.sp, textDecoration = TextDecoration.Underline,
            modifier = Modifier.testTag("horizon_question.privacy").clickable { onOpenPrivacy(HORIZON_PRIVACY_URL) },
        )
        Row(
            Modifier.fillMaxWidth().padding(top = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.End),
        ) {
            OutlinedButton(onClick = { onAnswer(true) }, modifier = Modifier.testTag("horizon_question.ask")) {
                Text(localized("ui.horizon_submission.ask"))
            }
            Button(
                onClick = { onAnswer(false) }, modifier = Modifier.testTag("horizon_question.never"),
                colors = ButtonDefaults.buttonColors(containerColor = StarColors.accent),
            ) { Text(localized("ui.horizon_submission.never")) }
        }
    }
}
