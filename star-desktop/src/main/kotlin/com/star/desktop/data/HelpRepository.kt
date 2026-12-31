package com.star.desktop.data

import com.star.desktop.engine.StarClient
import com.star.desktop.engine.StarRpcException
import com.star.desktop.i18n.localized

/** One entry of the machine report a help request carries. */
data class HelpSystemEntry(val key: String, val value: String)

/** What the relay answered: an issue, or the engine's `error_code` (`rate_limited|disabled|rejected:<code>|server|network`). */
data class HelpOutcome(
    val issueNumber: Int, val issueUrl: String, val errorCode: String,
    /** Logs asked for that did not arrive (the issue is open all the same). */
    val failedLogs: List<String> = emptyList(),
) {
    val ok: Boolean get() = errorCode.isEmpty()
}

/** One log file a help request would attach: its name and its size on disk, before trimming. */
data class HelpLogFile(val name: String, val size: Long)

/** The files a help request would attach and the folder they are in (empty when the engine does not say). */
data class HelpLogList(val folder: String, val files: List<HelpLogFile>)

/** The engine's help RPCs, as the help dialog uses them; tests stand in for it. */
interface HelpRepository {
    suspend fun systemReport(extra: Map<String, String>): List<HelpSystemEntry>
    suspend fun listLogs(): HelpLogList
    suspend fun submit(summary: String, description: String, includeSystem: Boolean, extra: Map<String, String>, attachLogs: Boolean = false): HelpOutcome
}

class EngineHelpRepository(private val clientProvider: () -> StarClient?) : HelpRepository {
    private fun c(): StarClient = clientProvider() ?: throw StarRpcException(-1, localized("ui.engine_not_connected"))

    override suspend fun systemReport(extra: Map<String, String>): List<HelpSystemEntry> =
        c().getSystemReport("desktop", extra).entriesList.map { HelpSystemEntry(it.key, it.value) }

    override suspend fun listLogs(): HelpLogList =
        c().listHelpLogs().let { r -> HelpLogList(r.folder, r.logsList.map { HelpLogFile(it.name, it.size) }) }

    override suspend fun submit(summary: String, description: String, includeSystem: Boolean, extra: Map<String, String>, attachLogs: Boolean): HelpOutcome {
        val answer = c().submitHelp(summary, description, includeSystem, "desktop", extra, attachLogs)
        return HelpOutcome(answer.issueNumber, answer.issueUrl, answer.errorCode, answer.failedLogsList.toList())
    }
}
