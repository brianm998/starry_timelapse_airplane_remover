package com.star.desktop.util

import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asComposeImageBitmap
import org.jetbrains.skia.Bitmap

/**
 * An empty bitmap for a test that starts no Compose UI. Compose's own `ImageBitmap(w, h)` throws "No Compose UI graphics implementation is
 * registered" there, unless an earlier test class in the same JVM happened to start one.
 */
internal fun plainBitmap(width: Int, height: Int): ImageBitmap =
    Bitmap().apply { check(allocN32Pixels(width, height)) }.asComposeImageBitmap()
