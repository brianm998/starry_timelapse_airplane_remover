package com.star.desktop.ui.sequence

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.material3.LocalContentColor
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.text
import androidx.compose.ui.text.AnnotatedString
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/** The icons of the bar's buttons when tight (the gui's `gearshape.2.fill`, `chart.bar.fill` and `film`). */
enum class BottomBarIcon { PROCESS, STATUS, RENDER }

/**
 * [icon] in the button's content colour, saying [words]. It is drawn and not a character: which symbols a font has differs between the
 * platforms, and none of these must look like the settings gear or the play button beside them.
 */
@Composable
fun BottomBarIconImage(icon: BottomBarIcon, words: String) {
    val color = LocalContentColor.current
    Canvas(Modifier.size(BOTTOM_BAR_BUTTON_ICON).semantics { text = AnnotatedString(words) }) {
        when (icon) {
            BottomBarIcon.PROCESS -> {
                gear(color, Offset(size.width * 0.36f, size.height * 0.38f), size.width * 0.34f)
                gear(color, Offset(size.width * 0.72f, size.height * 0.72f), size.width * 0.26f)
            }
            BottomBarIcon.STATUS -> listOf(0.45f, 0.95f, 0.7f).forEachIndexed { i, height ->
                drawRect(color, Offset(size.width * (0.06f + i * 0.32f), size.height * (1f - height)), Size(size.width * 0.24f, size.height * height))
            }
            BottomBarIcon.RENDER -> film(color)
        }
    }
}

/** A toothed ring of outer radius [radius] around [centre]. */
private fun DrawScope.gear(color: Color, centre: Offset, radius: Float) {
    drawCircle(color, radius * 0.56f, centre, style = Stroke(radius * 0.42f))
    repeat(8) { i ->
        val angle = i * PI.toFloat() / 4
        val direction = Offset(cos(angle), sin(angle))
        drawLine(color, centre + direction * (radius * 0.65f), centre + direction * radius, radius * 0.34f)
    }
}

/** A length of film: two rails of sprocket holes either side of the pictures. */
private fun DrawScope.film(color: Color) {
    val w = size.width
    val h = size.height
    val line = w * 0.08f
    drawRect(color, Offset(line / 2, h * 0.1f), Size(w - line, h * 0.8f), style = Stroke(line))
    for (x in listOf(0.27f, 0.73f)) drawLine(color, Offset(w * x, h * 0.1f), Offset(w * x, h * 0.9f), line)
    drawLine(color, Offset(w * 0.27f, h * 0.5f), Offset(w * 0.73f, h * 0.5f), line)
    for (y in listOf(0.36f, 0.64f)) {
        drawLine(color, Offset(0f, h * y), Offset(w * 0.27f, h * y), line)
        drawLine(color, Offset(w * 0.73f, h * y), Offset(w, h * y), line)
    }
}
