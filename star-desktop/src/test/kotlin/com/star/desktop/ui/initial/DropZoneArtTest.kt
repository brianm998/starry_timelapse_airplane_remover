package com.star.desktop.ui.initial

import com.star.desktop.ui.components.StarArt
import kotlin.test.Test
import kotlin.test.assertEquals

class DropZoneArtTest {
    @Test
    fun hoverShowsCatchingRobot() {
        assertEquals(StarArt.ART_DROP_HOVER, dropZoneArt(hovering = true))
        assertEquals(StarArt.ART_DROP, dropZoneArt(hovering = false))
    }

    /** A2: a drag entering the window expands the zone; leaving or dropping clears it. */
    @Test
    fun dragEnterExpandsAndExitClears() {
        val e = DropExpansion()
        assertEquals(false, e.expanded)
        e.entered()
        assertEquals(true, e.expanded)
        e.exited()
        assertEquals(false, e.expanded)
        e.entered()
        e.dropped()
        assertEquals(false, e.expanded)
    }

    /** The grown rectangle starts at the zone's and ends at the window's. */
    @Test
    fun growthRunsFromZoneToWindow() {
        val zone = androidx.compose.ui.geometry.Rect(100f, 200f, 300f, 300f)
        val window = androidx.compose.ui.geometry.Rect(16f, 16f, 984f, 784f)
        assertEquals(zone, lerpRect(zone, window, 0f))
        assertEquals(window, lerpRect(zone, window, 1f))
    }

    /** A1: the drop target is the window's, and a drop anywhere reaches the same opener the zone used. */
    @Test
    fun theWindowTakesTheDrop() {
        val source = java.io.File("src/main/kotlin/com/star/desktop/ui/initial/InitialView.kt").readText()
        val window = source.substringBefore("BoxWithConstraints(").length
        assertEquals(true, source.indexOf(".dragAndDropTarget(", window) in window until source.indexOf("private fun DropZone"))
        assertEquals(true, "handleDroppedFiles(vm, files)" in source)
        assertEquals(false, "dragAndDropTarget" in source.substringAfter("private fun DropZone("))
    }
}
