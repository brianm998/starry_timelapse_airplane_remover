package com.star.desktop.ui.dialogs

import com.google.gson.JsonObject
import com.google.gson.JsonParser
import com.star.desktop.domain.RenderVideo
import com.star.desktop.i18n.Strings
import com.star.proto.CodecCaps
import com.star.proto.EncoderCaps
import com.star.proto.VideoCapabilities
import com.star.proto.VideoEncodeSettings
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** `gherkin/ui/vectors/renderCascade.json` and `durationFormat.json`, which StarCore's and the gui's tests read too (#4561). */
class RenderCascadeVectorTest {
    private fun vectors(name: String): JsonObject {
        val file = listOf(File("../gherkin/ui/vectors/$name"), File("gherkin/ui/vectors/$name")).first { it.isFile }
        return JsonParser.parseString(file.readText()).asJsonObject
    }

    private fun JsonObject.strings(key: String) = getAsJsonArray(key).map { it.asString }

    @Test fun everyCaseGivesTheSharedChoice() {
        val file = vectors("renderCascade.json")
        val caps = VideoCapabilities.newBuilder()
        for (codec in file.getAsJsonArray("codecs").map { it.asJsonObject }) {
            val c = CodecCaps.newBuilder().setCodec(codec["codec"].asString).addAllDefaultMuxers(codec.strings("defaultMuxers"))
            for (e in codec.getAsJsonArray("encoders").map { it.asJsonObject }) {
                c.addEncoders(EncoderCaps.newBuilder().setEncoder(e["encoder"].asString).addAllPixelFormats(e.strings("pixelFormats")).addAllMuxers(e.strings("muxers")))
            }
            caps.addCodecs(c)
        }
        val built = caps.build()
        val cases = file.getAsJsonArray("cases").map { it.asJsonObject }
        assertTrue(cases.isNotEmpty())
        for (case in cases) {
            fun choice(key: String) = case.getAsJsonObject(key).let {
                VideoChoice(it["codec"].asString, it["encoder"].asString, it["pixelFormat"].asString, it["muxer"].asString, 24.0)
            }
            val wanted: VideoEncodeSettings = choice("wanted").toSettings()
            assertEquals(choice("expected"), resolveVideoChoice(built, wanted, case["codecChanged"].asBoolean), case["name"].asString)
        }
    }

    @Test fun aLengthIsSaidAsTheSharedVectorsSay() {
        val before = Strings.languageOverride
        Strings.setOverride("en")
        try {
            for (case in vectors("durationFormat.json").getAsJsonArray("cases").map { it.asJsonObject }) {
                assertEquals(case["expected"].asString, RenderVideo.formatLength(case["seconds"].asDouble))
            }
        } finally {
            Strings.setOverride(before)
        }
    }
}
