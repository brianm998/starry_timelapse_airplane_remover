package com.star.desktop.data

import com.star.desktop.engine.StarClient
import com.star.desktop.engine.StarRpcException
import com.star.desktop.i18n.localized

/** One entry of the machine report a help request carries. */
data class HelpSystemEntry(val key: String, val value: String)

/** What the relay answered: an issue, or the engine's `error_code` (`rate_limited|disabled|rejected:<code>|server|network`). */
data class HelpOutcome(val issueNumber: Int, val issueUrl: String, val errorCode: String) {
    val ok: Boolean get() = errorCode.isEmpty()
}

/** The engine's help RPCs, as the help dialog uses them; tests stand in for it. */
interface HelpRepository {
    suspend fun systemReport(extra: Map<String, String>): List<HelpSystemEntry>
    suspend fun submit(summary: String, description: String, includeSystem: Boolean, extra: Map<String, String>): HelpOutcome
}

class EngineHelpRepository(private val clientProvider: () -> StarClient?) : HelpRepository {
    private fun c(): StarClient = clientProvider() ?: throw StarRpcException(-1, localized("ui.engine_not_connected"))

    override suspend fun systemReport(extra: Map<String, String>): List<HelpSystemEntry> =
        c().getSystemReport("desktop", extra).entriesList.map { HelpSystemEntry(it.key, it.value) }

    override suspend fun submit(summary: String, description: String, includeSystem: Boolean, extra: Map<String, String>): HelpOutcome {
        val answer = c().submitHelp(summary, description, includeSystem, "desktop", extra)
        return HelpOutcome(answer.issueNumber, answer.issueUrl, answer.errorCode)
    }
}
