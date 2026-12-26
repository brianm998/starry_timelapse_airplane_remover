package com.star.desktop.domain

import com.google.gson.JsonParser
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** `gherkin/ui/vectors/numberInput.json`: the same file StarCore's `NumberInputVectorTests` reads. */
class NumberInputVectorTest {
    private val doc = JsonParser.parseString(
        listOf(File("../gherkin/ui/vectors/numberInput.json"), File("gherkin/ui/vectors/numberInput.json")).first { it.isFile }.readText(),
    ).asJsonObject

    @Test fun parse() {
        val cases = doc.getAsJsonArray("parse")
        assertTrue(cases.size() > 10)
        for (e in cases) {
            val c = e.asJsonObject
            val text = c["text"].asString
            val decimal = c["decimal"].asBoolean
            val got = FieldInput.normalized(text, decimal)?.toDoubleOrNull()
            val want = if (c["expected"].isJsonNull) null else c["expected"].asDouble
            assertEquals(want, got, "\"$text\" decimal=$decimal")
            if (decimal) assertEquals(want, FieldInput.double(text, 0.0, 1e9), "double \"$text\"")
            else assertEquals(want?.toInt(), FieldInput.int(text, 0, Int.MAX_VALUE), "int \"$text\"")
        }
    }

    @Test fun keypointDivisorField() {
        val cases = doc.getAsJsonArray("keypointDivisor")
        assertTrue(cases.size() > 5)
        for (e in cases) {
            val c = e.asJsonObject
            val text = c["text"].asString
            assertEquals(if (c["expected"].isJsonNull) null else c["expected"].asDouble, KeypointDivisor.parse(text), "\"$text\"")
        }
    }

    @Test fun format() {
        for (e in doc.getAsJsonArray("format")) {
            val c = e.asJsonObject
            assertEquals(c["expected"].asString, FieldInput.plain(c["value"].asDouble))
        }
    }
}
