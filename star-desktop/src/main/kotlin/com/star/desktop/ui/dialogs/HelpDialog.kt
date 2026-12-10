package com.star.desktop.ui.dialogs

import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.domain.HelpRequestModel
import com.star.desktop.i18n.localized
import com.star.desktop.ui.theme.StarColors
import com.star.desktop.util.OpenUrl

/** "Get help with a problem" (macOS `HelpRequestView`). Esc cancels; Return does nothing, so a stray key never sends anything. */
@Composable
fun HelpDialog(model: HelpRequestModel, openUrl: (String) -> Unit = { OpenUrl.browse(it) }) {
    LaunchedEffect(model) { model.appear() }
    val clipboard = LocalClipboardManager.current
    PromptCard(onScrimClick = null, onDefaultAction = {}, onEscape = model::close, maxWidth = 620.dp) {
        Column(
            Modifier.width(572.dp).heightIn(max = 640.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(localized("help.title"), color = StarColors.textPrimary, fontWeight = FontWeight.SemiBold, fontSize = 18.sp)
            val sent = model.state as? HelpRequestModel.State.Sent
            if (sent != null) {
                Text(model.sentMessage.orEmpty(), color = StarColors.textPrimary, fontSize = 14.sp, modifier = Modifier.testTag("helpdialog.sent"))
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Button(onClick = { openUrl(sent.url) }, colors = ButtonDefaults.buttonColors(containerColor = StarColors.accent),
                           modifier = Modifier.testTag("helpdialog.open")) { Text(localized("help.open_in_browser")) }
                    OutlinedButton(onClick = { clipboard.setText(AnnotatedString(sent.url)) }, modifier = Modifier.testTag("helpdialog.copy")) {
                        Text(localized("help.copy_link"))
                    }
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                    OutlinedButton(onClick = model::close, modifier = Modifier.testTag("helpdialog.done")) { Text(localized("ui.ok")) }
                }
                return@Column
            }
            val sending = model.state == HelpRequestModel.State.Sending
            Text(localized("help.summary"), color = StarColors.textPrimary, fontSize = 14.sp)
            OutlinedTextField(
                value = model.summary, onValueChange = model::updateSummary, singleLine = true, enabled = !sending,
                modifier = Modifier.fillMaxWidth().testTag("helpdialog.summary"),
            )
            Text("${model.summary.length}/${HelpRequestModel.maxSummary}", color = StarColors.textSecondary, fontSize = 12.sp,
                 modifier = Modifier.testTag("helpdialog.counter"))
            Text(localized("help.what_happened"), color = StarColors.textPrimary, fontSize = 14.sp)
            OutlinedTextField(
                value = model.description, onValueChange = model::updateDescription, enabled = !sending,
                placeholder = { Text(localized("help.what_happened.placeholder"), color = StarColors.textSecondary, fontSize = 13.sp) },
                modifier = Modifier.fillMaxWidth().height(160.dp).testTag("helpdialog.description"),
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                Checkbox(checked = model.includeSystem, onCheckedChange = { model.includeSystem = it }, enabled = !sending,
                         modifier = Modifier.testTag("helpdialog.include_system"))
                Text(localized("help.include_system"), color = StarColors.textPrimary, fontSize = 14.sp)
            }
            if (model.includeSystem) {
                Box(Modifier.fillMaxWidth().height(150.dp).border(1.dp, StarColors.textSecondary.copy(alpha = 0.4f)).testTag("helpdialog.preview")) {
                    Text(model.previewText, color = StarColors.textSecondary, fontSize = 12.sp, fontFamily = FontFamily.Monospace,
                         modifier = Modifier.verticalScroll(rememberScrollState()).padding(8.dp))
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Checkbox(checked = model.attachLogs, onCheckedChange = { model.attachLogs = it }, enabled = !sending && model.canAttachLogs,
                         modifier = Modifier.testTag("helpdialog.attach_logs"))
                Text(localized("help.logs.attach"), color = if (model.canAttachLogs) StarColors.textPrimary else StarColors.textSecondary, fontSize = 14.sp)
            }
            if (!model.canAttachLogs) {
                Text(localized("help.logs.none"), color = StarColors.textSecondary, fontSize = 12.sp, modifier = Modifier.testTag("helpdialog.logs_none"))
            } else if (model.attachLogs) {
                Column(Modifier.testTag("helpdialog.logs"), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    for (log in model.logFiles) {
                        Text("${log.name} (${formatSize(log.size)})", color = StarColors.textSecondary, fontSize = 12.sp, fontFamily = FontFamily.Monospace)
                    }
                    Text(localized("help.logs.privacy"), color = StarColors.textSecondary, fontSize = 13.sp)
                    OutlinedButton(onClick = model::showLogs, modifier = Modifier.testTag("helpdialog.show_logs")) { Text(localized("help.logs.open_folder")) }
                }
            }
            Text(localized("help.public_notice"), color = StarColors.yellow, fontSize = 13.sp)
            model.errorKey?.let { Text(localized(it), color = StarColors.yellow, fontSize = 13.sp, modifier = Modifier.testTag("helpdialog.error")) }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End, verticalAlignment = Alignment.CenterVertically) {
                if (sending && model.logsToSend.isNotEmpty()) {
                    Text(localized("help.logs.uploading", model.logsToSend.size), color = StarColors.textSecondary, fontSize = 12.sp,
                         modifier = Modifier.testTag("helpdialog.log_progress"))
                    Box(Modifier.padding(start = 10.dp))
                }
                if (sending) CircularProgressIndicator(Modifier.size(20.dp).testTag("helpdialog.progress"), strokeWidth = 2.dp)
                Box(Modifier.padding(start = 10.dp))
                OutlinedButton(onClick = model::close, modifier = Modifier.testTag("helpdialog.cancel")) { Text(localized("ui.cancel")) }
                Box(Modifier.padding(start = 10.dp))
                Button(onClick = model::send, enabled = model.canSend, colors = ButtonDefaults.buttonColors(containerColor = StarColors.accent),
                       modifier = Modifier.testTag("helpdialog.send")) { Text(localized("help.send")) }
            }
        }
    }
}

/** A size on disk as the dialog shows it: bytes, KB or MB. */
internal fun formatSize(bytes: Long): String = when {
    bytes < 1024 -> "$bytes B"
    bytes < 1024 * 1024 -> "${bytes / 1024} KB"
    else -> {
        val megabytes = "%.1f".format(java.util.Locale.ROOT, bytes / (1024.0 * 1024.0))
        "$megabytes MB"
    }
}
