package com.star.desktop.domain

import java.util.Locale

/**
 * What the settings sheet accepts in a number field: a number from [min] to [max], both inclusive (macOS's `EditableNumberView` excludes its upper
 * bound, so 8 was refused where "1 to 8" was offered). Anything else is not applied and is said so, and Save waits until it is put right.
 */
object FieldInput {
    /**
     * The canonical text [text] says as a number, or null: whitespace trimmed, a lone comma read as the point when there is no point, anything
     * else (a sign, an exponent, a stray letter) is not a number. Nothing is stripped. `gherkin/ui/vectors/numberInput.json` holds the cases.
     */
    fun normalized(text: String, decimal: Boolean): String? {
        var s = text.trim()
        if (decimal && '.' !in s && s.count { it == ',' } == 1) s = s.replace(',', '.')
        val digit = { c: Char -> c in '0'..'9' }
        if (!decimal) return s.takeIf { it.isNotEmpty() && it.all(digit) }
        if (s.count { it == '.' } > 1 || !s.all { digit(it) || it == '.' } || s.none(digit)) return null
        return s
    }

    /** The whole number [text] says, if it is within [min]..[max]. */
    fun int(text: String, min: Int, max: Int): Int? = normalized(text, false)?.toIntOrNull()?.takeIf { it in min..max }

    /** The number [text] says, if it is finite and within [min]..[max]. */
    fun double(text: String, min: Double, max: Double): Double? =
        normalized(text, true)?.toDoubleOrNull()?.takeIf { it.isFinite() && it in min..max }

    /** [value] as a plain decimal, never in exponent form: "8", "0.0005". */
    fun plain(value: Double): String = java.math.BigDecimal.valueOf(value).stripTrailingZeros().toPlainString()

    /** A bound as the message says it: "4" or "0.001", never "4.0". */
    fun bound(value: Double): String = when {
        value == Math.rint(value) -> value.toLong().toString()
        else -> String.format(Locale.ROOT, "%g", value).trimEnd('0').trimEnd('.')
    }
}
