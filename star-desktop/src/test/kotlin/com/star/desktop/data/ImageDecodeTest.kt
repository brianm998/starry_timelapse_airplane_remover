package com.star.desktop.data

import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asSkiaBitmap
import androidx.compose.ui.graphics.toComposeImageBitmap
import com.star.desktop.ui.sequence.edit.OutlierOverlay
import java.awt.color.ColorSpace
import java.awt.color.ICC_Profile
import java.awt.image.BufferedImage
import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.io.File
import java.util.zip.CRC32
import java.util.zip.DeflaterOutputStream
import javax.imageio.ImageIO
import kotlin.math.abs
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** A mutable bitmap is copied whole on every draw, and the decoder that avoids the copy must not change what is shown. */
class ImageDecodeTest {
    private val width = 64
    private val height = 48

    /** A smooth colour gradient: smooth, so two JPEG decoders differ only by rounding. */
    private fun gradient(type: Int): BufferedImage {
        val image = BufferedImage(width, height, type)
        for (y in 0 until height) for (x in 0 until width) {
            val alpha = if (type == BufferedImage.TYPE_INT_ARGB) 100 + x * 2 else 255
            image.setRGB(x, y, (alpha shl 24) or ((40 + x * 3) shl 16) or ((60 + y * 3) shl 8) or (220 - x - y))
        }
        return image
    }

    private fun encoded(image: BufferedImage, format: String): ByteArray {
        val out = ByteArrayOutputStream()
        assertTrue(ImageIO.write(image, format, out), "no $format writer")
        return out.toByteArray()
    }

    private val profile: ByteArray get() = ICC_Profile.getInstance(ColorSpace.CS_LINEAR_RGB).data

    /** [jpeg] with [profile] in an APP2 segment after the start-of-image marker and the JFIF header. */
    private fun withProfile(jpeg: ByteArray): ByteArray {
        val afterJfif = 4 + (((jpeg[4].toInt() and 0xFF) shl 8) or (jpeg[5].toInt() and 0xFF))
        val out = ByteArrayOutputStream()
        val data = DataOutputStream(out)
        data.write(jpeg, 0, afterJfif)
        val name = "ICC_PROFILE\u0000".toByteArray()
        data.writeShort(0xFFE2)
        data.writeShort(2 + name.size + 2 + profile.size)
        data.write(name)
        data.write(1)
        data.write(1)
        data.write(profile)
        data.write(jpeg, afterJfif, jpeg.size - afterJfif)
        return out.toByteArray()
    }

    /** [png] with [profile] in an iCCP chunk after IHDR. */
    private fun withPngProfile(png: ByteArray): ByteArray {
        val body = ByteArrayOutputStream()
        body.write("iCCP".toByteArray())
        body.write("linear\u0000".toByteArray())
        body.write(0)
        DeflaterOutputStream(body).use { it.write(profile) }
        val chunk = body.toByteArray()
        val afterHeader = 8 + 25
        val out = ByteArrayOutputStream()
        val data = DataOutputStream(out)
        data.write(png, 0, afterHeader)
        data.writeInt(chunk.size - 4)
        data.write(chunk)
        data.writeInt(CRC32().apply { update(chunk) }.value.toInt())
        data.write(png, afterHeader, png.size - afterHeader)
        return out.toByteArray()
    }

    private fun file(bytes: ByteArray, suffix: String): File =
        File.createTempFile("decode", suffix).also { it.deleteOnExit(); it.writeBytes(bytes) }

    private fun assertImmutable(bitmap: ImageBitmap?) = assertTrue(assertNotNull(bitmap).asSkiaBitmap().isImmutable, "mutable bitmap")

    /** Every channel of every pixel of [actual] is within [tolerance] of what ImageIO and Compose's converter make of [bytes]. */
    private fun assertAsImageIO(name: String, bytes: ByteArray, actual: ImageBitmap, tolerance: Int) {
        val expected = ImageIO.read(bytes.inputStream()).toComposeImageBitmap().asSkiaBitmap()
        val got = actual.asSkiaBitmap()
        assertEquals(expected.width, got.width, name)
        assertEquals(expected.height, got.height, name)
        for (y in 0 until got.height) for (x in 0 until got.width) {
            val e = expected.getColor(x, y)
            val g = got.getColor(x, y)
            for (shift in intArrayOf(24, 16, 8, 0)) {
                assertTrue(
                    abs(((e shr shift) and 0xFF) - ((g shr shift) and 0xFF)) <= tolerance,
                    "$name at $x,$y: ImageIO ${e.toUInt().toString(16)}, decoded ${g.toUInt().toString(16)}",
                )
            }
        }
    }

    @Test
    fun loadedPicturesAreImmutable() {
        val rgb = gradient(BufferedImage.TYPE_INT_RGB)
        assertImmutable(ImageCache.loadFromDisk(file(encoded(rgb, "jpg"), ".jpg").path))
        assertImmutable(ImageCache.loadFromDisk(file(encoded(rgb, "png"), ".png").path))
        // read by ImageIO, not the codec
        assertImmutable(ImageCache.loadFromDisk(file(encoded(gradient(BufferedImage.TYPE_BYTE_GRAY), "png"), ".png").path))
        assertImmutable(ImageCache.loadFromDisk(file(encoded(rgb, "bmp"), ".bmp").path))
    }

    @Test
    fun overlayBitmapsAreImmutable() {
        assertImmutable(OutlierOverlay.Pixels(2, 2, IntArray(4) { 0x80FF0000.toInt() }).toImageBitmap())
    }

    @Test
    fun theCodecGivesImageIOsColours() {
        val rgb = gradient(BufferedImage.TYPE_INT_RGB)
        val jpeg = encoded(rgb, "jpg")
        val png = encoded(rgb, "png")
        val cases = listOf(
            Triple("jpeg", jpeg, 3),
            Triple("jpeg with a profile", withProfile(jpeg), 5),
            Triple("png", png, 0),
            Triple("png with a profile", withPngProfile(png), 0),
            Triple("png with alpha", encoded(gradient(BufferedImage.TYPE_INT_ARGB), "png"), 0),
        )
        for ((name, bytes, tolerance) in cases) {
            val decoded = assertNotNull(ImageCache.decodeWithCodec(bytes), "$name was not decoded by the codec")
            assertAsImageIO(name, bytes, decoded, tolerance)
        }
    }

    @Test
    fun greyAndSixteenBitPicturesKeepImageIOsColours() {
        val grey = gradient(BufferedImage.TYPE_BYTE_GRAY)
        val cases = listOf(
            Triple("grey jpeg", encoded(grey, "jpg"), ".jpg"),
            Triple("grey png", encoded(grey, "png"), ".png"),
            Triple("16-bit png", encoded(gradient(BufferedImage.TYPE_USHORT_GRAY), "png"), ".png"),
        )
        for ((name, bytes, suffix) in cases) {
            assertNull(ImageCache.decodeWithCodec(bytes), name)
            assertAsImageIO(name, bytes, assertNotNull(ImageCache.loadFromDisk(file(bytes, suffix).path)), 0)
        }
    }
}
