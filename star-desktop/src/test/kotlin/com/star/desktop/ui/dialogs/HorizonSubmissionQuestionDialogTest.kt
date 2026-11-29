package com.star.desktop.ui.dialogs

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.runComposeUiTest
import com.star.desktop.domain.HorizonSubmissionPreference
import com.star.desktop.i18n.Strings
import com.star.desktop.ui.theme.StarTheme
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals

/** The one-time horizon submission question and its card on the Preferences screen. */
@OptIn(ExperimentalTestApi::class)
class HorizonSubmissionQuestionDialogTest {
    @BeforeTest fun english() = Strings.setOverride("en")
    @AfterTest fun systemLanguage() = Strings.setOverride(null)

    private val answers = mutableListOf<Boolean>()
    private val opened = mutableListOf<String>()

    private fun ComposeUiTest.showQuestion() = setContent {
        StarTheme { HorizonSubmissionQuestionDialog(onAnswer = { answers += it }, onOpenPrivacy = { opened += it }) }
    }

    @Test fun theQuestionOffersBothAnswersAndThePrivacyLink() = runComposeUiTest {
        showQuestion()
        onNodeWithText("Help improve horizon detection?").assertIsDisplayed()
        onNodeWithTag("horizon_question.privacy").performClick()
        assertEquals(listOf(HORIZON_PRIVACY_URL), opened)
        assertEquals(emptyList(), answers, "reading the privacy text answers nothing")
        onNodeWithText("Ask each time").performClick()
        onNodeWithText("Never").performClick()
        assertEquals(listOf(true, false), answers)
    }

    @Test fun returnAndEscapeAnswerNever() = runComposeUiTest {
        showQuestion()
        waitForIdle()
        onNodeWithTag("prompt.card").performKeyInput { pressKey(Key.Enter) }
        onNodeWithTag("prompt.card").performKeyInput { pressKey(Key.Escape) }
        assertEquals(listOf(false, false), answers)
    }

    @Test fun theCardSelectsNeitherUntilOneIsChosen() = runComposeUiTest {
        var selected by mutableStateOf(HorizonSubmissionPreference.UNSET)
        setContent {
            StarTheme { HorizonSubmissionCard(selected, onOpenPrivacy = { opened += it }) { selected = it } }
        }
        val ask = onNodeWithTag("preferences.horizon_submission.ask")
        val never = onNodeWithTag("preferences.horizon_submission.never")
        ask.assertIsNotSelected()
        never.assertIsNotSelected()
        onNodeWithText("Not set").assertIsDisplayed()

        ask.performClick()
        assertEquals(HorizonSubmissionPreference.ASK, selected)
        ask.assertIsSelected()
        never.assertIsNotSelected()
        onNodeWithText("Not set").assertDoesNotExist()

        never.performClick()
        assertEquals(HorizonSubmissionPreference.NEVER, selected)
        never.assertIsSelected()
        ask.assertIsNotSelected()

        onNodeWithTag("preferences.horizon_submission.privacy").performClick()
        assertEquals(listOf(HORIZON_PRIVACY_URL), opened)
    }
}
