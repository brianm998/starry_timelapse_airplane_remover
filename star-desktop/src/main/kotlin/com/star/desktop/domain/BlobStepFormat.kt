package com.star.desktop.domain

import java.util.Locale

/** How a blob step's parameter is shown and read in the Blob Processing window (macOS `StepRowView`). */
object BlobStepFormat {
    /** An integer parameter as a whole number, any other with two decimals. */
    fun show(value: Double, isInteger: Boolean): String =
        if (isInteger) value.toLong().toString() else String.format(Locale.ROOT, "%.2f", value)

    /** The parameters that are a 16-bit pixel intensity, which the core refuses outside [INTENSITIES]. */
    private val INTENSITY_NAMES = setOf("minPixelIntensity", "intensityFloor")
    private val INTENSITIES = 0..65535

    /**
     * What was typed as the number it means, or null if it is not one or the core would refuse it for the parameter [name] (the field then goes
     * back to what it was). An integer parameter takes whole numbers only.
     */
    fun parse(text: String, isInteger: Boolean, name: String = ""): Double? {
        val t = text.trim()
        if (!isInteger) return t.toDoubleOrNull()?.takeIf { it.isFinite() }
        return t.toIntOrNull()?.takeIf { name !in INTENSITY_NAMES || it in INTENSITIES }?.toDouble()
    }
}
