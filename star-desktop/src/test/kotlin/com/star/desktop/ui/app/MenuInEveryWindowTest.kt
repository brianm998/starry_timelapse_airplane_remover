package com.star.desktop.ui.app

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * M9 of the parity plan: the menu bar, and the shortcuts on it, were the main window's alone, so with the outlier table, the alignment window,
 * the blob window or the debug window focused there was no menu. macOS has one menu bar for the app; here each window carries the same one.
 * Compose has no test host for windows (§6.3), so this reads `Main.kt`.
 */
class MenuInEveryWindowTest {
    @Test fun everyWindowHasTheMenu() {
        val source = listOf(File("src/main/kotlin/com/star/desktop/Main.kt"), File("star-desktop/src/main/kotlin/com/star/desktop/Main.kt")).first { it.isFile }.readText()
        val windows = Regex("""(?m)^\s*Window\(""").findAll(source).count()
        assertTrue(windows >= 5, "the main window and the four others")
        assertEquals(windows, Regex("""StarMenuBar\(vm\)""").findAll(source).count(), "a window without the menu bar: its shortcuts do nothing")
    }

    /**
     * The gui's window titles (`StarApp.swift`): `ui.star_alignment_info`, not the heading the window holds inside. The outlier window's title
     * follows its frame as the gui's does (`navigationTitle` "Outliers for frame N", E6): `outlierWindowTitle`, whose own test pins the text.
     */
    @Test fun secondaryWindowTitlesAreTheGuis() {
        val source = listOf(File("src/main/kotlin/com/star/desktop/Main.kt"), File("star-desktop/src/main/kotlin/com/star/desktop/Main.kt")).first { it.isFile }.readText()
        val titles = Regex("""title = localized\("([^"]+)"""").findAll(source).map { it.groupValues[1] }.toList()
        assertTrue("title = com.star.desktop.ui.windows.outlierWindowTitle(" in source, "the outlier window is not titled with its frame")
        assertTrue("ui.star_alignment_info" in titles, "window titles: $titles")
        assertTrue("ui.star_outlier_info_window" !in titles && "ui.alignment_2" !in titles, "the old titles are still a Window's: $titles")
    }
}
