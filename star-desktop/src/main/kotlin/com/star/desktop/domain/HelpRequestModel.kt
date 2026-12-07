package com.star.desktop.domain

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.star.desktop.data.HelpOutcome
import com.star.desktop.data.HelpRepository
import com.star.desktop.data.HelpSystemEntry
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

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
) {
    sealed interface State {
        data object Editing : State
        data object Sending : State
        data class Sent(val number: Int, val url: String) : State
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
    /** The system details that will be sent; empty until the engine has answered. */
    var preview: List<HelpSystemEntry> by mutableStateOf(emptyList())
        private set

    fun updateSummary(text: String) { summary = text.take(maxSummary).replace("\n", " ") }
    fun updateDescription(text: String) { description = text.take(maxDescription) }

    val previewText: String get() = preview.joinToString("\n") { "${it.key}: ${it.value}" }
    val canSend: Boolean get() = summary.isNotBlank() && state == State.Editing

    fun appear() {
        scope.launch { preview = runCatching { repository.systemReport(extra) }.getOrDefault(emptyList()) }
    }

    fun send() {
        if (!canSend) return
        state = State.Sending
        errorKey = null
        scope.launch {
            val outcome = try {
                repository.submit(summary.trim(), description, includeSystem, extra)
            } catch (e: Exception) {
                HelpOutcome(0, "", "network")
            }
            if (outcome.ok) state = State.Sent(outcome.issueNumber, outcome.issueUrl)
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
