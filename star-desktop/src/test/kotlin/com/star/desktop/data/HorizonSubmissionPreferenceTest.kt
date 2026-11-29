package com.star.desktop.data

import com.google.gson.JsonObject
import com.google.gson.JsonParser
import com.star.desktop.domain.HorizonSubmissionPreference
import com.star.desktop.domain.HorizonSubmissionQuestion
import com.star.desktop.i18n.Strings
import com.star.desktop.ui.dialogs.HORIZON_PRIVACY_URL
import java.io.File
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * "Help improve horizon detection": how it is kept in `~/.star.userprefs.json` and what offering the submission prompt does, against
 * `gherkin/ui/vectors/horizonSubmission.json` (the gui's `HorizonSubmissionPreferenceTests` runs the same file). `user.home` is a temp
 * directory.
 */
class HorizonSubmissionPreferenceTest {
    private lateinit var home: File
    private var savedHome: String? = null

    @BeforeTest fun redirectHome() {
        savedHome = System.getProperty("user.home")
        home = Files.createTempDirectory("star-horizon-prefs").toFile()
        System.setProperty("user.home", home.absolutePath)
    }

    @AfterTest fun restoreHome() {
        savedHome?.let { System.setProperty("user.home", it) } ?: System.clearProperty("user.home")
        home.deleteRecursively()
        Strings.setOverride(null)
    }

    private val file get() = File(home, ".star.userprefs.json")

    private fun onDisk(): JsonObject = JsonParser.parseString(file.readText()).asJsonObject

    private val vector: JsonObject = JsonParser.parseString(
        listOf("../gherkin/ui/vectors/horizonSubmission.json", "gherkin/ui/vectors/horizonSubmission.json")
            .map(::File).first { it.exists() }.readText(),
    ).asJsonObject

    private fun state(name: String) = HorizonSubmissionPreference.valueOf(name.uppercase())

    @Test fun theKeyAndThePrivacyLinkAreTheVectors() {
        assertEquals(vector["key"].asString, HorizonSubmissionPreference.KEY)
        assertEquals(vector["privacyURL"].asString, HORIZON_PRIVACY_URL)
    }

    /** Includes what the macOS app writes: the same key holding "ask" or "never". */
    @Test fun aStoredValueIsReadAsTheVectorSays() {
        for (case in vector.getAsJsonArray("read").map { it.asJsonObject }) {
            val stored = case["stored"].takeUnless { it.isJsonNull }?.asString
            val json = JsonObject().apply { if (stored != null) addProperty(HorizonSubmissionPreference.KEY, stored) }
            file.writeText(json.toString())
            assertEquals(state(case["state"].asString), LocalPreferences().horizonSubmission, "stored $stored")
        }
    }

    @Test fun theChoicePersistsAcrossInstancesAndKeepsOtherKeys() {
        file.writeText("""{"language":"de","aKeyOnlyTheMacHas":true}""")
        for (choice in listOf(HorizonSubmissionPreference.ASK, HorizonSubmissionPreference.NEVER)) {
            LocalPreferences().horizonSubmission = choice
            assertEquals(choice, LocalPreferences().horizonSubmission)
            assertEquals(choice.stored, onDisk()[HorizonSubmissionPreference.KEY].asString)
            assertEquals("de", onDisk()["language"].asString)
            assertTrue(onDisk()["aKeyOnlyTheMacHas"].asBoolean)
        }
        LocalPreferences().horizonSubmission = HorizonSubmissionPreference.UNSET
        assertFalse(onDisk().has(HorizonSubmissionPreference.KEY), "unset writes no key")
        assertEquals("de", onDisk()["language"].asString)
    }

    @Test fun offeringThePromptDoesWhatTheVectorSays() {
        for (case in vector.getAsJsonArray("gate").map { it.asJsonObject }) {
            val prefs = LocalPreferences()
            prefs.horizonSubmission = state(case["state"].asString)
            val question = HorizonSubmissionQuestion(prefs)
            var runs = 0
            question.offer { runs++ }
            val did = when {
                question.showing.value -> "question"
                runs == 1 -> "prompt"
                else -> "nothing"
            }
            assertEquals(case["offer"].asString, did, case["state"].asString)
        }
    }

    @Test fun askEachTimeIsStoredAndRunsTheHeldPromptOnceWithNoSecondQuestion() {
        val question = HorizonSubmissionQuestion(LocalPreferences())
        var first = 0
        var second = 0
        question.offer { first++ }
        question.offer { second++ }
        assertEquals(0, first + second, "held until the question is answered")
        question.answer(ask = true)
        assertEquals(0 to 1, first to second, "the newer prompt replaces the held one")
        assertFalse(question.showing.value)
        assertEquals(HorizonSubmissionPreference.ASK, LocalPreferences().horizonSubmission)
        question.answer(ask = true)
        assertEquals(1, second)
        question.offer { first++ }
        assertFalse(question.showing.value)
        assertEquals(1, first)
    }

    @Test fun neverIsStoredAndNothingRunsThenOrLater() {
        val question = HorizonSubmissionQuestion(LocalPreferences())
        var runs = 0
        question.offer { runs++ }
        question.answer(ask = false)
        assertEquals(HorizonSubmissionPreference.NEVER, LocalPreferences().horizonSubmission)
        question.offer { runs++ }
        assertFalse(question.showing.value)
        assertEquals(0, runs)
    }

    @Test fun anAnswerWithNoQuestionUpChangesNothing() {
        HorizonSubmissionQuestion(LocalPreferences()).answer(ask = true)
        assertEquals(HorizonSubmissionPreference.UNSET, LocalPreferences().horizonSubmission)
        assertFalse(file.exists())
    }

    @Test fun theStringsAreInEveryLanguage() {
        val keys = listOf("ui.help_improve_horizon_detection") +
            listOf("question", "explanation", "ask", "never", "change_later", "privacy").map { "ui.horizon_submission.$it" }
        Strings.setOverride("en")
        val english = keys.associateWith { com.star.desktop.i18n.localized(it) }
        for (code in Strings.languages.map { it.code }) {
            Strings.setOverride(code)
            for (key in keys) {
                val text = com.star.desktop.i18n.localized(key)
                assertFalse(text == key, "$code: $key is missing")
                if (code != "en") assertFalse(text == english[key], "$code: $key is English")
            }
        }
    }
}
