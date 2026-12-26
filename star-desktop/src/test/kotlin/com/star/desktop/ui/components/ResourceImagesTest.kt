package com.star.desktop.ui.components

import androidx.compose.ui.graphics.asSkiaBitmap
import com.star.desktop.domain.ToolType
import com.star.desktop.ui.sequence.edit.ToolCursors
import kotlin.test.Test
import kotlin.test.assertTrue

/** Every image the code names loads, and decodes to an immutable bitmap. */
class ResourceImagesTest {
    private fun assertLoads(path: String) {
        val bitmap = decodeResourceImage(path)
        assertTrue(bitmap.width > 0 && bitmap.height > 0, "$path is empty")
        assertTrue(bitmap.asSkiaBitmap().isImmutable, "$path decoded to a mutable bitmap")
    }

    @Test
    fun everyArtSlotLoads() {
        for (art in StarArt.entries) assertLoads(art.resourcePath)
    }

    @Test
    fun everyToolIconAndCursorLoads() {
        for (tool in ToolType.entries) assertLoads("icons/${tool.iconBaseName}.png")
        // The tools' own cursors, and the ones shown while hovering an outlier group.
        val groupBases = ToolType.entries.flatMap { tool ->
            listOf(true, false).mapNotNull { ToolCursors.groupCursorBase(tool, it) }
        }
        for (base in (ToolType.entries.mapNotNull { it.cursorBaseName } + groupBases).distinct()) {
            assertLoads("icons/${base}_crosshair.png")
            assertLoads("icons/${base}_pointing.png")
        }
    }
}
