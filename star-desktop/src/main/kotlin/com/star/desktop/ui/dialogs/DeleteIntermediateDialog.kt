package com.star.desktop.ui.dialogs

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.domain.CleanupPrompt
import com.star.desktop.i18n.localized
import com.star.desktop.ui.app.AppViewModel
import com.star.desktop.ui.components.ArtImage
import com.star.desktop.ui.components.HoverTip
import com.star.desktop.ui.components.StarArt
import com.star.desktop.ui.theme.StarColors

/**
 * "Delete the intermediate files? Frees N GB", put up once a video render has written its video (macOS `DeleteIntermediateView`). Delete runs the
 * cli's cleanup (`RunCleanup`): the working files, and for a video source the output frames and the frames extracted from it; config.json, the
 * video that went in and the video that came out are kept. Keep leaves everything; "Don't ask me again" keeps and stops this being asked (it is
 * Preferences' "Offer to delete intermediate files after rendering" turned off). Return is Keep, so a stray key never deletes anything.
 */
@Composable
fun DeleteIntermediateDialog(app: AppViewModel, prompt: CleanupPrompt) {
    PromptCard(onScrimClick = null, onDefaultAction = { app.keepIntermediateData() }, onEscape = { app.keepIntermediateData() }) {
        Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            ArtImage(StarArt.ART_DONE, fitting = 96)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(localized("ui.delete_intermediate_files"), color = StarColors.textPrimary, fontWeight = FontWeight.SemiBold, fontSize = 18.sp)
                Text(
                    localized("ui.delete_intermediate_files_frees", prompt.sizeText),
                    color = StarColors.textSecondary, fontSize = 13.sp, modifier = Modifier.testTag("cleanup.size"),
                )
                if (prompt.removesFrames) {
                    Text(localized("ui.delete_intermediate_files_frames"), color = StarColors.textSecondary, fontSize = 13.sp)
                }
            }
        }
        Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            HoverTip(localized("ui.keep_the_files_and_stop_asking_after_a_render")) {
                OutlinedButton(onClick = { app.keepIntermediateData(dontAskAgain = true) }, modifier = Modifier.testTag("cleanup.never")) {
                    Text(localized("ui.don_t_ask_me_again"))
                }
            }
            Box(Modifier.weight(1f))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Button(
                    onClick = { app.keepIntermediateData() },
                    colors = ButtonDefaults.buttonColors(containerColor = StarColors.accent),
                    modifier = Modifier.testTag("cleanup.keep"),
                ) { Text(localized("ui.keep")) }
                OutlinedButton(onClick = { app.deleteIntermediateData() }, modifier = Modifier.testTag("cleanup.delete")) { Text(localized("ui.delete")) }
            }
        }
    }
}
