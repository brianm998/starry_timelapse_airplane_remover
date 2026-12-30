package com.star.desktop.ui.dialogs

import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.runComposeUiTest
import com.star.desktop.domain.HorizonSave
import com.star.desktop.domain.HorizonSubmissionDialogModel
import com.star.desktop.domain.HorizonSubmissionRequest
import com.star.desktop.domain.HorizonSubmissionUploads
import com.star.desktop.domain.StubHorizonSubmissions
import com.star.desktop.i18n.Strings
import com.star.desktop.ui.components.HorizonUploadIndicator
import com.star.desktop.ui.theme.StarTheme
import com.star.proto.HorizonSubmissionOptions
import com.star.proto.HorizonSubmissionPrecision
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals

/** The horizon submission dialog and the upload indicator. */
@OptIn(ExperimentalTestApi::class)
class HorizonSubmissionPromptDialogTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    private val stub = StubHorizonSubmissions()
    private val sent = mutableListOf<HorizonSubmissionOptions>()
    private var notNow = 0
    private var back = 0

    @BeforeTest fun english() = Strings.setOverride("en")
    @AfterTest fun systemLanguage() {
        scope.cancel()
        Strings.setOverride(null)
    }

    private fun model(stationary: Boolean = true): HorizonSubmissionDialogModel {
        val save = HorizonSave(0, true, listOf(10, 10), 2, 20)
        val request = HorizonSubmissionRequest(save, 0, null, listOf(save))
        return HorizonSubmissionDialogModel(scope, request, stationary, "s", stub).also {
            it.onSend = { options -> sent += options }
            it.onNotNow = { notNow++ }
            it.onBackToPainting = { back++ }
        }
    }

    private fun ComposeUiTest.show(model: HorizonSubmissionDialogModel) {
        setContent { StarTheme { HorizonSubmissionPromptDialog(model) } }
        waitForIdle()
    }

    // Unmerged: the card's `clickable` merges its descendants, which hides the tags of plain nodes (preview, estimate, licence).
    private fun ComposeUiTest.node(tag: String) = onNodeWithTag("horizon_submission.$tag", useUnmergedTree = true)

    @Test fun theDialogShowsItsPartsAndSendIsEnabledFromTheStart() = runComposeUiTest {
        show(model())
        for (tag in listOf("preview", "estimate", "licence", "full_resolution", "extra.1", "extra.8", "extra.24", "extra.48", "tag.trees_near", "tag.city_lights")) {
            node(tag).assertExists()
        }
        onNodeWithText("What you send may be used to test and improve star; not published.").assertExists()
        onNodeWithText("Frames: 2. About 2 MB to upload.").assertExists()
        node("precision.exact").assertIsNotSelected()
        node("precision.approximate").assertIsNotSelected()
        node("extra.1").assertIsSelected()
        node("send").assertIsEnabled()
        node("instruction").assertDoesNotExist()

        node("extra.8").performScrollTo().performClick()
        onNodeWithText("Frames: 9. About 9 MB to upload.").assertExists()
        node("tag.snow").performScrollTo().performClick()
        node("precision.exact").performScrollTo().performClick()
        node("instruction").assertDoesNotExist()
        node("send").assertIsEnabled().performClick()
        assertEquals(listOf("snow"), sent.single().tagsList.toList())
        assertEquals(8, sent.single().extraFrames)
    }

    @Test fun sendWithNoPrecisionAsksAndExactSendsAtOnce() = runComposeUiTest {
        show(model())
        node("tag.snow").performScrollTo().performClick()
        node("send").performClick()
        assertEquals(emptyList(), sent)
        node("precision_needed.exact").assertExists()
        node("precision_needed.exact").performClick()
        assertEquals(HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_EXACT, sent.single().precision)
        assertEquals(listOf("snow"), sent.single().tagsList.toList())
    }

    @Test fun approximateInTheQuestionShowsTheInstructionAndSendsNothing() = runComposeUiTest {
        show(model())
        node("send").performClick()
        node("precision_needed.approximate").performClick()
        assertEquals(emptyList(), sent)
        node("precision_needed.exact").assertDoesNotExist()
        node("instruction").assertExists()
        node("send").performClick()
        assertEquals(HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_APPROXIMATE, sent.single().precision)
    }

    @OptIn(ExperimentalTestApi::class)
    @Test fun escapeAndCancelCloseOnlyTheQuestionAndReturnSendsNothing() = runComposeUiTest {
        show(model())
        node("send").performClick()
        onRoot().performKeyInput { pressKey(Key.Enter) }
        assertEquals(emptyList(), sent)
        node("precision_needed.exact").assertExists()
        onRoot().performKeyInput { pressKey(Key.Escape) }
        node("precision_needed.exact").assertDoesNotExist()
        assertEquals(0, notNow)
        assertEquals(emptyList(), sent)

        node("send").performClick()
        node("precision_needed.cancel").performClick()
        node("precision_needed.exact").assertDoesNotExist()
        assertEquals(0, notNow)
        assertEquals(emptyList(), sent)
    }

    @Test fun approximateShowsTheGroundInstructionAndBackToPaintingSendsNothing() = runComposeUiTest {
        show(model())
        node("precision.approximate").performScrollTo().performClick()
        node("precision.approximate").assertIsSelected()
        onNodeWithText("Paint uncertain areas as ground. Some sky marked as ground is fine; ground marked as sky is not.").assertExists()
        node("back").performScrollTo().performClick()
        assertEquals(1, back)
        assertEquals(emptyList(), sent)
        assertEquals(emptyList(), stub.starts)
    }

    @Test fun thirteenPaintedFramesAreSaidEverywhereInTheDialog() = runComposeUiTest {
        stub.painted = (0 until 13).toList()
        show(model(stationary = false))
        onNodeWithText("Send these 13 horizons?").assertExists()
        node("set_explanation").assertExists()
        onNodeWithText("The 13 selected frames are sent together as one submission.").assertExists()
        onNodeWithText("Are these horizons exact, or approximate (trees, branches, complex obstructions)?").assertExists()
        onNodeWithText("Send 13 horizons").assertExists()
        node("send").performClick()
        onNodeWithText("Before sending, say whether these horizons are exact", substring = true).assertExists()
    }

    @Test fun theStripChoosesWhichFramesAreSent() = runComposeUiTest {
        stub.painted = (0 until 13).toList()
        show(model(stationary = false))
        onNodeWithText("Frame 0, 1 of 13").assertExists()
        node("frame.0").assertIsSelected()
        node("include_all").assertDoesNotExist()

        node("include.1").performScrollTo().performClick()
        onNodeWithText("Send 12 horizons").assertExists()
        node("include_all").assertExists()
        node("include_all").performScrollTo().performClick()
        onNodeWithText("Send 13 horizons").assertExists()

        node("frame.2").performScrollTo().performClick()
        onNodeWithText("Frame 2, 3 of 13").assertExists()
        onRoot().performKeyInput { pressKey(Key.DirectionRight) }
        onNodeWithText("Frame 3, 4 of 13").assertExists()
        onRoot().performKeyInput { pressKey(Key.DirectionLeft) }
        onNodeWithText("Frame 2, 3 of 13").assertExists()
        onRoot().performKeyInput { pressKey(Key.Enter) }
        assertEquals(emptyList(), sent)
        onRoot().performKeyInput { pressKey(Key.Escape) }
        assertEquals(1, notNow)
    }

    @Test fun aFrameGetsItsOwnDetailsAndGivesThemUp() = runComposeUiTest {
        stub.painted = (0 until 13).toList()
        show(model(stationary = false))
        node("precision.exact").performScrollTo().performClick()
        node("scope.all").assertIsSelected()
        node("use_set").assertDoesNotExist()
        onNodeWithText("● Approximate", useUnmergedTree = true).assertDoesNotExist()

        node("scope.frame").performScrollTo().performClick()
        onNodeWithText("Is this horizon exact, or approximate (trees, branches, complex obstructions)?").assertExists()
        node("precision.approximate").performScrollTo().performClick()
        node("instruction").assertExists()
        node("back").assertExists()
        onNodeWithText("● Approximate", useUnmergedTree = true).assertExists()
        node("use_set").performScrollTo().performClick()
        node("use_set").assertDoesNotExist()
        node("instruction").assertDoesNotExist()
        node("precision.exact").assertIsSelected()

        node("precision.approximate").performScrollTo().performClick()
        node("send").performClick()
        assertEquals(HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_EXACT, sent.single().precision)
        assertEquals(listOf(0), sent.single().frameDetailsList.map { it.frameIndex })
    }

    @Test fun withoutAStripThereIsNoScopeChoice() = runComposeUiTest {
        show(model())
        node("scope.all").assertDoesNotExist()
        node("scope.frame").assertDoesNotExist()
    }

    @Test fun withNothingIncludedSendIsDisabled() = runComposeUiTest {
        stub.painted = listOf(0, 1)
        show(model(stationary = false))
        node("include.0").performScrollTo().performClick()
        node("send").assertIsEnabled()
        node("include.1").performScrollTo().performClick()
        node("send").assertIsNotEnabled()
    }

    @Test fun oneHorizonReadsAsBefore() = runComposeUiTest {
        stub.painted = listOf(0, 1, 2)
        show(model())
        onNodeWithText("Send this horizon?").assertExists()
        node("set_explanation").assertDoesNotExist()
        onNodeWithText("Is this horizon exact, or approximate (trees, branches, complex obstructions)?").assertExists()
        onNodeWithText("Send").assertExists()
    }

    @Test fun theIndicatorSaysHowManyHorizons() = runComposeUiTest {
        setContent {
            StarTheme {
                HorizonUploadIndicator(
                    listOf(
                        HorizonSubmissionUploads.Item(1, null, HorizonSubmissionUploads.State.Preparing, 13),
                        HorizonSubmissionUploads.Item(2, "b", HorizonSubmissionUploads.State.Uploading(40), 13),
                        HorizonSubmissionUploads.Item(3, "c", HorizonSubmissionUploads.State.Done("abc123"), 13),
                    ),
                    onDismiss = {},
                )
            }
        }
        onNodeWithText("Preparing the submission of 13 horizons…").assertExists()
        onNodeWithText("Uploading the submission of 13 horizons: 40%").assertExists()
        onNodeWithText("Submission of 13 horizons sent. ID: abc123").assertExists()
    }

    @Test fun aMovingSequenceHasNoExtraControls() = runComposeUiTest {
        show(model(stationary = false))
        for (tag in listOf("full_resolution", "extra.1", "extra.48")) node(tag).assertDoesNotExist()
    }

    @Test fun returnSendsNothingAndEscapeIsNotNow() = runComposeUiTest {
        val model = model()
        model.precision = HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_EXACT
        show(model)
        onNodeWithTag("prompt.card").performKeyInput { pressKey(Key.Enter) }
        assertEquals(emptyList(), sent)
        assertEquals(0, notNow)
        onNodeWithTag("prompt.card").performKeyInput { pressKey(Key.Escape) }
        assertEquals(1, notNow)
        node("not_now").performClick()
        assertEquals(2, notNow)
    }

    @Test fun theIndicatorShowsProgressThenTheIdWithACopyButton() = runComposeUiTest {
        val dismissed = mutableListOf<Long>()
        setContent {
            StarTheme {
                HorizonUploadIndicator(
                    listOf(
                        HorizonSubmissionUploads.Item(1, "a", HorizonSubmissionUploads.State.Uploading(40)),
                        HorizonSubmissionUploads.Item(2, "b", HorizonSubmissionUploads.State.Done("abc123")),
                        HorizonSubmissionUploads.Item(3, "c", HorizonSubmissionUploads.State.Failed("offline", retryable = true)),
                    ),
                    onDismiss = { dismissed += it },
                )
            }
        }
        onNodeWithText("Uploading the horizon submission: 40%").assertExists()
        onNodeWithText("Horizon submission sent. ID: abc123").assertExists()
        onNodeWithText("star will try again the next time it starts.").assertExists()
        onNodeWithTag("horizon_upload.copy").assertExists()
        onNodeWithText("Copy ID").assertExists()
    }

    // In a UI test only because Compose's Path() needs a graphics backend, which a Compose UI registers.
    @Test fun thePreviewDrawsTheSavedLineWhereThePictureIs() = runComposeUiTest {
        val rect = fittedPreview(200, 100, Size(400f, 400f))
        assertEquals(Rect(0f, 100f, 400f, 300f), rect)
        val path = previewPath(HorizonSave(0, true, listOf(50, 50, -1, 25, 25), 5, 100), rect)
        assertEquals(Rect(0f, 150f, 320f, 200f), path.getBounds())
    }
}
