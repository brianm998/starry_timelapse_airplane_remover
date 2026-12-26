package com.star.desktop.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asSkiaBitmap
import androidx.compose.ui.graphics.painter.BitmapPainter
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.graphics.toComposeImageBitmap
import org.jetbrains.skia.Image
import java.io.FileNotFoundException

/** Decodes a PNG or JPEG on the classpath into an immutable bitmap, so Skia draws it without copying it each time. */
internal fun decodeResourceImage(path: String): ImageBitmap {
    val stream = StarArt::class.java.classLoader.getResourceAsStream(path) ?: throw FileNotFoundException(path)
    val image = Image.makeFromEncoded(stream.use { it.readBytes() })
    return try {
        image.toComposeImageBitmap().also { it.asSkiaBitmap().setImmutable() }
    } finally {
        image.close()
    }
}

/** A painter for a PNG or JPEG in `resources/`, decoded once for as long as it stays on screen. */
@Composable
fun resourcePainter(path: String): Painter = remember(path) { BitmapPainter(decodeResourceImage(path)) }
