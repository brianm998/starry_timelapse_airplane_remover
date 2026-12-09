package com.star.desktop.ui.dialogs

import com.star.desktop.data.HelpOutcome
import com.star.desktop.data.HelpRepository
import com.star.desktop.data.HelpSystemEntry
import com.star.desktop.domain.HelpRequestModel
import com.star.desktop.i18n.Strings
import com.star.desktop.i18n.localized
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** A2, A3 of the in-app help, on the dialog's model with a fake repository (the macOS `HelpRequestViewModelTests`' twin). */
@OptIn(ExperimentalCoroutinesApi::class)
class HelpDialogTest {
    @BeforeTest fun english() = Strings.setOverride("en")
    @AfterTest fun systemLanguage() = Strings.setOverride(null)

    private class Fake(var outcome: HelpOutcome = HelpOutcome(42, "https://github.com/x/y/issues/42", "")) : HelpRepository {
        val entries = listOf(HelpSystemEntry("star.version", "1.2"), HelpSystemEntry("jvm.version", "21"))
        var includeSystem: Boolean? = null
        var sentSummary: String? = null
        var sentDescription: String? = null
        override suspend fun systemReport(extra: Map<String, String>) = entries
        override suspend fun submit(summary: String, description: String, includeSystem: Boolean, extra: Map<String, String>): HelpOutcome {
            this.includeSystem = includeSystem; sentSummary = summary; sentDescription = description
            return outcome
        }
    }

    private fun model(fake: Fake) = HelpRequestModel(TestScope(UnconfinedTestDispatcher()), fake, emptyMap())

    @Test fun sendIsDisabledUntilThereIsASummary() {
        val m = model(Fake())
        assertFalse(m.canSend)
        m.updateSummary("   ")
        assertFalse(m.canSend)
        m.updateSummary("It crashes")
        assertTrue(m.canSend)
    }

    @Test fun theLimitsAreEnforced() {
        val m = model(Fake())
        m.updateSummary("a".repeat(300))
        assertEquals(120, m.summary.length)
        m.updateDescription("b".repeat(25_000))
        assertEquals(20_000, m.description.length)
    }

    @Test fun theToggleDecidesWhetherSystemDetailsAreSent() {
        val off = Fake(); val a = model(off)
        a.updateSummary("s"); a.includeSystem = false; a.send()
        assertEquals(false, off.includeSystem)
        val on = Fake(); val b = model(on)
        b.appear(); b.updateSummary("s"); b.send()
        assertEquals(true, on.includeSystem)
        assertEquals("star.version: 1.2\njvm.version: 21", b.previewText, "the preview is the entries the engine sends")
    }

    @Test fun successShowsTheIssueNumberAndLink() {
        val m = model(Fake()); m.updateSummary("s"); m.send()
        assertEquals(HelpRequestModel.State.Sent(42, "https://github.com/x/y/issues/42"), m.state)
        assertEquals("Sent: issue #42", localized("help.sent", 42))
    }

    @Test fun eachErrorShowsItsMessageAndKeepsTheText() {
        val cases = mapOf("rate_limited" to "help.error.rate_limited", "disabled" to "help.error.disabled", "rejected:too_long" to "help.error.rejected",
                          "server" to "help.error.server", "network" to "help.error.network")
        for ((code, key) in cases) {
            val m = model(Fake(HelpOutcome(0, "", code)))
            m.updateSummary("keep me"); m.updateDescription("and me"); m.send()
            assertEquals(key, m.errorKey)
            assertEquals(HelpRequestModel.State.Editing, m.state)
            assertEquals("keep me", m.summary); assertEquals("and me", m.description)
            assertTrue(m.canSend, "the user can retry")
            assertTrue(localized(key).isNotBlank())
        }
        val ok = model(Fake()); ok.updateSummary("s"); ok.send()
        assertNull(ok.errorKey)
    }
}
