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
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.domain.DownloadVideoModel
import com.star.desktop.i18n.localized
import com.star.desktop.ui.components.defaultAction
import com.star.desktop.ui.components.modalScrim
import com.star.desktop.ui.initial.chooseDirectory
import com.star.desktop.ui.theme.StarColors
import com.star.desktop.ui.theme.StarShapes
import com.star.desktop.ui.components.StarIndeterminateBar

/**
 * "Load Video from URL…" (macOS `DownloadVideoSheetView`, in the same order and words): a link, the folder to save in, progress with Cancel,
 * and the refusals inline so the link can be fixed and tried again. A finished download goes to the video import dialog through
 * [DownloadVideoModel]'s `onDone`.
 */
@Composable
fun DownloadVideoDialog(model: DownloadVideoModel, onClose: () -> Unit) {
    val url by model.url.collectAsState()
    val folder by model.folder.collectAsState()
    val downloading by model.downloading.collectAsState()
    val error by model.error.collectAsState()
    // read so the bar and its text follow the bytes
    model.received.collectAsState().value
    model.total.collectAsState().value

    // Return downloads, and does nothing while the link is empty or a download is going; Esc cancels.
    Box(
        Modifier.fillMaxSize().background(StarColors.scrim).modalScrim()
            .defaultAction({ if (model.canDownload()) model.start() }, onEscape = onClose),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            modifier = Modifier.widthIn(max = 520.dp).clip(StarShapes.card).background(StarColors.prefsCard)
                .clickable(enabled = false) {}.padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(localized("ui.download_video_title"), color = StarColors.textPrimary, fontWeight = FontWeight.SemiBold, fontSize = 18.sp)
            Text(localized("ui.download_video_explainer"), color = StarColors.textSecondary, fontSize = 12.sp)

            Text(localized("ui.download_video_link"), color = StarColors.textPrimary, fontSize = 13.sp)
            OutlinedTextField(
                value = url,
                onValueChange = model::setUrl,
                singleLine = true,
                enabled = !downloading,
                placeholder = { Text("https://") },
                modifier = Modifier.fillMaxWidth().testTag("downloadvideo.url"),
            )

            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(localized("ui.download_video_folder"), color = StarColors.textPrimary, fontSize = 13.sp)
                Text(folder, color = StarColors.textSecondary, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                OutlinedButton(
                    enabled = !downloading,
                    onClick = { chooseDirectory(localized("ui.download_video_title"), folder)?.let(model::setFolder) },
                    modifier = Modifier.testTag("downloadvideo.folder"),
                ) { Text(localized("ui.download_video_choose_folder")) }
            }

            if (downloading) {
                val fraction = model.progressFraction()
                if (fraction != null) LinearProgressIndicator(progress = { fraction }, modifier = Modifier.fillMaxWidth())
                else StarIndeterminateBar(modifier = Modifier.fillMaxWidth())
                Text(model.progressText(), color = StarColors.textSecondary, fontSize = 11.sp)
            }
            error?.let { Text(it, color = androidx.compose.ui.graphics.Color.Red, fontSize = 12.sp, modifier = Modifier.testTag("downloadvideo.error")) }

            Row(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.End)) {
                OutlinedButton(onClick = onClose, modifier = Modifier.testTag("downloadvideo.cancel")) { Text(localized("ui.cancel")) }
                Button(
                    onClick = model::start,
                    enabled = model.canDownload(),
                    colors = ButtonDefaults.buttonColors(containerColor = StarColors.accent),
                    modifier = Modifier.testTag("downloadvideo.start"),
                ) { Text(localized("ui.download_video_start")) }
            }
        }
    }
}
