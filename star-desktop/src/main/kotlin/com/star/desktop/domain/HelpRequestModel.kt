package com.star.desktop.domain

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.star.desktop.data.HelpLogFile
import com.star.desktop.data.HelpOutcome
import com.star.desktop.data.HelpRepository
import com.star.desktop.data.HelpSystemEntry
import kotlinx.coroutines.CoroutineScope
import com.star.desktop.i18n.localized
import com.star.desktop.util.FileReveal
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/**
 * "Get help with a problem" (macOS `HelpRequestViewModel`): what the dialog holds and what Send passes on. The summary is required and at
 * most [maxSummary] characters, the description at most [maxDescription]. With the system details on, what is sent is exactly [preview].
 */
class HelpRequestModel(
    private val scope: CoroutineScope,
    private val repository: HelpRepository,
    /** `jvm.version`, `jvm.vendor`, `desktop.version`: what only this client knows. */
    private val extra: Map<String, String>,
    private val onClose: () -> Unit = {},
    private val reveal: (File) -> Boolean = FileReveal::reveal,
) {
    sealed interface State {
        data object Editing : State
        data object Sending : State
        data class Sent(val number: Int, val url: String, val withLogs: Boolean = false, val failedLogs: List<String> = emptyList()) : State
    }

    var summary by mutableStateOf("")
        private set
    var description by mutableStateOf("")
        private set
    var includeSystem by mutableStateOf(true)
    var state: State by mutableStateOf(State.Editing)
        private set
    /** The catalogue key of the message for the last failure; null when there is none. */
    var errorKey: String? by mutableStateOf(null)
        private set
    /** "Attach recent logs". Off by default; with it off no log is listed as sent or sent. */
    var attachLogs by mutableStateOf(false)
    /** The files the engine would attach, newest first; empty until it has answered. */
    var logFiles: List<HelpLogFile> by mutableStateOf(emptyList())
        private set
    /** The folder of [logFiles], for "Open folder"; null until the engine has said. */
    var logFolder: File? = null
        private set
    /** The system details that will be sent; empty until the engine has answered. */
    var preview: List<HelpSystemEntry> by mutableStateOf(emptyList())
        private set

    fun updateSummary(text: String) { summary = text.take(maxSummary).replace("\n", " ") }
    fun updateDescription(text: String) { description = text.take(maxDescription) }

    val previewText: String get() = preview.joinToString("\n") { "${it.key}: ${it.value}" }
    val canSend: Boolean get() = summary.isNotBlank() && state == State.Editing

    /** No log files: the toggle is disabled and says "No logs found". */
    val canAttachLogs: Boolean get() = logFiles.isNotEmpty()
    /** The files that will be sent: all of [logFiles] when the toggle is on, none otherwise. */
    val logsToSend: List<HelpLogFile> get() = if (attachLogs && canAttachLogs) logFiles else emptyList()

    /** The message shown after sending. */
    val sentMessage: String? get() {
        val sent = state as? State.Sent ?: return null
        return when {
            !sent.withLogs -> localized("help.sent", sent.number)
            sent.failedLogs.isEmpty() -> localized("help.logs.sent", sent.number)
            else -> localized("help.logs.partial", sent.number, sent.failedLogs.joinToString(", "))
        }
    }

    /** Shows the first log in the file manager (its folder when there is none), so the user can read the logs first. */
    fun showLogs() {
        val folder = logFolder ?: return
        val target = logFiles.firstOrNull()?.let { File(folder, it.name) }?.takeIf { it.exists() } ?: folder
        scope.launch { val _ = withContext(Dispatchers.IO) { reveal(target) } }
    }

    fun appear() {
        scope.launch {
            val listed = runCatching { repository.listLogs() }.getOrNull() ?: return@launch
            logFolder = listed.folder.takeIf { it.isNotEmpty() }?.let(::File)
            logFiles = listed.files
        }
        scope.launch { preview = runCatching { repository.systemReport(extra) }.getOrDefault(emptyList()) }
    }

    fun send() {
        if (!canSend) return
        state = State.Sending
        errorKey = null
        val attach = logsToSend.isNotEmpty()
        scope.launch {
            val outcome = try {
                repository.submit(summary.trim(), description, includeSystem, extra, attach)
            } catch (e: Exception) {
                HelpOutcome(0, "", "network")
            }
            if (outcome.ok) state = State.Sent(outcome.issueNumber, outcome.issueUrl, attach, outcome.failedLogs)
            else { errorKey = errorKeyFor(outcome.errorCode); state = State.Editing }
        }
    }

    fun close() = onClose()

    companion object {
        const val maxSummary = 120
        const val maxDescription = 20_000

        fun errorKeyFor(code: String): String = when {
            code == "rate_limited" -> "help.error.rate_limited"
            code == "disabled" -> "help.error.disabled"
            code.startsWith("rejected") -> "help.error.rejected"
            code == "network" -> "help.error.network"
            else -> "help.error.server"
        }

        fun extraFor(version: String?): Map<String, String> = linkedMapOf(
            "jvm.version" to System.getProperty("java.version").orEmpty(),
            "jvm.vendor" to System.getProperty("java.vendor").orEmpty(),
            "desktop.version" to (version ?: "unknown"),
        )
    }
}
