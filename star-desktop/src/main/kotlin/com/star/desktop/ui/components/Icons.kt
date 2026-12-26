package com.star.desktop.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.painter.Painter
import com.star.desktop.domain.ToolType

/** Painter for a tool's PNG icon (re-exported from the macOS asset catalog into `resources/icons/`). */
@Composable
fun toolPainter(tool: ToolType): Painter = resourcePainter("icons/${tool.iconBaseName}.png")
