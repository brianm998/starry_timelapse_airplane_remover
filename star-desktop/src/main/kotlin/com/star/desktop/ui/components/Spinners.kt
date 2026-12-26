package com.star.desktop.ui.components

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.progressSemantics
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ProgressIndicatorDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.star.desktop.ui.dialogs.LocalWindowShowing

/** True for what is drawn under a modal that covers it: the screen under the processing window. Provided in `StarApp`. */
val LocalUnderModal = compositionLocalOf { false }

/**
 * Whether an endless animation is to stand still: nobody can see it (the window is hidden or minimized, or the processing window is over
 * it) or motion is reduced. An animation that never ends keeps Compose's frame clock, and the software Skia renderer, drawing back to back
 * (BUG-006).
 */
@Composable
internal fun motionStands(): Boolean = LocalReduceMotion.current || !LocalWindowShowing.current || LocalUnderModal.current

/** The indeterminate spinner every screen uses: Material's while it can be seen, a still arc while [motionStands]. */
@Composable
fun StarSpinner(
    modifier: Modifier = Modifier,
    color: Color = ProgressIndicatorDefaults.circularColor,
    strokeWidth: Dp = ProgressIndicatorDefaults.CircularStrokeWidth,
) {
    if (!motionStands()) {
        CircularProgressIndicator(modifier, color = color, strokeWidth = strokeWidth)
        return
    }
    // Material's own size, which a size in [modifier] overrides.
    Canvas(modifier.progressSemantics().size(40.dp)) {
        val width = strokeWidth.toPx()
        drawArc(
            color, startAngle = -90f, sweepAngle = 270f, useCenter = false,
            topLeft = Offset(width / 2, width / 2), size = Size(size.width - width, size.height - width), style = Stroke(width),
        )
    }
}

/**
 * The indeterminate bar every screen uses: Material's while it can be seen. While [motionStands], a segment in the middle of the track,
 * where no determinate bar's fill starts, so it does not read as an amount done.
 */
@Composable
fun StarIndeterminateBar(
    modifier: Modifier = Modifier,
    color: Color = ProgressIndicatorDefaults.linearColor,
    trackColor: Color = ProgressIndicatorDefaults.linearTrackColor,
) {
    if (!motionStands()) {
        LinearProgressIndicator(modifier, color = color, trackColor = trackColor)
        return
    }
    Canvas(modifier.progressSemantics().size(240.dp, 4.dp)) {
        drawRect(trackColor)
        drawRect(color, topLeft = Offset(size.width * 0.35f, 0f), size = Size(size.width * 0.3f, size.height))
    }
}
