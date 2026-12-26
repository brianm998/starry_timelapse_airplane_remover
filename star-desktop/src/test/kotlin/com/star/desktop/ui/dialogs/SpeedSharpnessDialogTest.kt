package com.star.desktop.ui.dialogs

import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.onNodeWithText
import com.star.desktop.domain.KeypointDivisor
import com.star.desktop.i18n.localized
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.runDesktopComposeUiTest
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.star.desktop.i18n.Strings
import com.star.proto.KeypointDivisorAdvice
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

// The dialog scrolls vertically; the default 1024x768 test window cuts off its buttons once the text is a little taller (Windows' fonts are),
// so give it room instead of depending on the platform's font metrics.
private const val TALL_WIDTH = 1024
private const val TALL_HEIGHT = 2000

@OptIn(ExperimentalTestApi::class)
class SpeedSharpnessDialogTest {
    @BeforeTest fun english() = Strings.setOverride("en")
    @AfterTest fun systemLanguage() = Strings.setOverride(null)

    private fun advice(reduce: Boolean) = KeypointDivisorAdvice.newBuilder()
        .setAvailable(true).setReduceRecommended(reduce).setRecommendedDivisor(if (reduce) 1.5 else 1.0)
        .setImagePixels(42_400_000).setThresholdPixels(12_900_000).setFullResolutionConcurrency(10).setFrameConcurrency(36)
        .setPhysicalMemoryBytes(128L * 1024 * 1024 * 1024).build()

    @Test fun speedSharpnessModalOpensAndCloses() = runDesktopComposeUiTest(TALL_WIDTH, TALL_HEIGHT) {
        var open by mutableStateOf(true)
        var updated: Double? = null
        setContent {
            if (open) SpeedSharpnessDialog(initial = 4.0, advice = advice(reduce = true), onCancel = { open = false }, onUpdate = { updated = it; open = false })
        }
        // The whole of the old section: explanation, the three presets with the recommended badge, the custom field and the too-high warning
        // (4 is the warning's threshold), and both buttons. Found by what they say, so the registry of ids stays the ones both clients carry.
        onNodeWithText(KeypointDivisor.explanation(advice(reduce = true))).assertIsDisplayed()
        onAllNodes(isToggleable()).assertCountEquals(3)
        for (p in KeypointDivisor.presets) onNodeWithText(localized(p.nameKey)).assertIsDisplayed()
        onNodeWithText(localized("ui.recommended")).assertIsDisplayed()
        onNode(hasSetTextAction()).assertIsDisplayed()
        onNodeWithText(localized("ui.keypoint_too_high", "4")).assertIsDisplayed()
        onNodeWithTag("startup.speed.cancel").assertIsDisplayed()
        onNodeWithTag("startup.speed.update").performClick()
        waitForIdle()
        assertEquals(4.0, updated)
        onNodeWithTag("startup.speed.update").assertDoesNotExist()
    }

    @Test fun cancelIsLeftOfUpdateAndBothClose() = runDesktopComposeUiTest(TALL_WIDTH, TALL_HEIGHT) {
        var open by mutableStateOf(true)
        var cancelled = 0
        var updated = mutableListOf<Double>()
        setContent {
            if (open) SpeedSharpnessDialog(initial = 1.0, advice = null, onCancel = { cancelled++; open = false }, onUpdate = { updated += it; open = false })
        }
        val cancel = onNodeWithTag("startup.speed.cancel").fetchSemanticsNode().boundsInRoot
        val update = onNodeWithTag("startup.speed.update").fetchSemanticsNode().boundsInRoot
        assertTrue(cancel.right <= update.left, "Cancel is on the left: $cancel vs $update")

        // Cancel closes without handing a value over, even after the draft was edited.
        onAllNodes(isToggleable())[2].performClick()
        onNodeWithTag("startup.speed.cancel").performClick()
        waitForIdle()
        onNodeWithTag("startup.speed.update").assertDoesNotExist()
        assertEquals(1, cancelled)
        assertTrue(updated.isEmpty())

        // Update after typing a custom value hands that value over.
        open = true
        waitForIdle()
        onNode(hasSetTextAction()).performTextReplacement("3.2")
        onNodeWithTag("startup.speed.update").performClick()
        waitForIdle()
        onNodeWithTag("startup.speed.update").assertDoesNotExist()
        assertEquals(listOf(3.2), updated)
    }

    @Test fun textThatIsNotAValueIsMarkedWrong() = runDesktopComposeUiTest(TALL_WIDTH, TALL_HEIGHT) {
        var updated: Double? = null
        setContent { SpeedSharpnessDialog(initial = 2.0, advice = null, onCancel = {}, onUpdate = { updated = it }) }
        val problem = localized("ui.enter_a_number_from_a_to_b", "1", "8")
        onNodeWithText(problem).assertDoesNotExist()
        onNode(hasSetTextAction()).performTextReplacement("1,5")
        waitForIdle()
        onNodeWithText(problem).assertDoesNotExist()
        onNode(hasSetTextAction()).performTextReplacement("1.5,2")
        waitForIdle()
        onNodeWithText(problem).assertIsDisplayed()
        onNodeWithTag("startup.speed.update").performClick()
        waitForIdle()
        assertEquals(1.5, updated, "the refused text changed nothing")
    }

    /** The cleanup dialog's row button says Change; the sheet it opens still confirms with Update. */
    @Test fun rowButtonSaysChangeSheetConfirmSaysUpdate() = runDesktopComposeUiTest(TALL_WIDTH, TALL_HEIGHT) {
        var open by mutableStateOf(false)
        setContent {
            KeypointDivisorSummaryRow(1.5) { open = true }
            if (open) SpeedSharpnessDialog(initial = 1.5, advice = null, onCancel = { open = false }, onUpdate = { open = false })
        }
        onNodeWithTag("startup.removal.speed.update").assertTextEquals("Change")
        onNodeWithTag("startup.removal.speed.update").performClick()
        waitForIdle()
        onNodeWithTag("startup.speed.update").assertTextEquals("Update")
    }
}
