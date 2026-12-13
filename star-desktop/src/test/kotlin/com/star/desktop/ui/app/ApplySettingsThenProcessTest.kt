package com.star.desktop.ui.app

import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals

class ApplySettingsThenProcessTest {
    @Test
    fun aFailedUpdateReportsAndStartsNothing() = runBlocking {
        val log = mutableListOf<String>()
        applySettingsThenProcess(
            update = { throw IllegalStateException("nope") },
            report = { log += "report:${it.message}" }, close = { log += "close" }, process = { log += "process" },
        )
        assertEquals(listOf("report:nope"), log)
    }

    @Test
    fun aSuccessfulUpdateClosesThenProcesses() = runBlocking {
        val log = mutableListOf<String>()
        applySettingsThenProcess(
            update = { log += "update" },
            report = { log += "report" }, close = { log += "close" }, process = { log += "process" },
        )
        assertEquals(listOf("update", "close", "process"), log)
    }
}
