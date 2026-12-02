package com.star.desktop.data

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * `LocalPreferences` reads, prunes and writes `~/.star.userprefs.json` as soon as it is made, and an `AppViewModel` makes one: a test
 * that makes either has to point `user.home` somewhere of its own first, or it rewrites the preferences of whoever runs it.
 */
class PreferencesTestIsolationTest {
    @Test fun everyTestThatMakesPreferencesRedirectsTheHome() {
        val sources = listOf("src/test", "src/gherkinTest").flatMap { root ->
            File(root).walk().filter { it.extension == "kt" && it.name != "PreferencesTestIsolationTest.kt" }.toList()
        }
        val making = sources.filter { Regex("""\b(LocalPreferences|AppViewModel)\(""").containsMatchIn(it.readText()) }
        assertTrue(making.size >= 5, "found only ${making.map { it.name }}")
        val unredirected = making.filterNot { it.readText().contains("System.setProperty(\"user.home\"") }.map { it.name }
        assertEquals(emptyList(), unredirected, "these would use the real preferences file")
    }
}
