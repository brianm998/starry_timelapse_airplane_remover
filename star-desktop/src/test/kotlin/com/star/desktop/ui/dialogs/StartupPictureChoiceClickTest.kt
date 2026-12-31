package com.star.desktop.ui.dialogs

import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.runComposeUiTest
import com.star.desktop.ui.theme.StarTheme
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertSame

@OptIn(ExperimentalTestApi::class)
class StartupPictureChoiceClickTest {
    /** The feature runner presses a button through its own action; anything else gets a pointer click, which a relayout can lose. */
    @Test fun aPictureChoiceIsAButtonPressedByItsOwnAction() = runComposeUiTest {
        var clicks = 0
        val choice = CAMERA_CHOICES[0]
        setContent { StarTheme { PictureChoice(choice) { clicks++ } } }

        val node = onNodeWithTag(choice.tag)
        node.assert(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Button))
        node.performSemanticsAction(SemanticsActions.OnClick)
        waitForIdle()

        assertEquals(1, clicks)
    }

    @Test fun theFirstFrameOutlivesTheStepAndIsLoadedOncePerSession() = runComposeUiTest {
        var step by mutableStateOf(1)
        var session by mutableStateOf("a")
        val loads = ArrayList<String>()
        val frames = mapOf("a" to ImageBitmap(4, 4), "b" to ImageBitmap(4, 4))
        var shownByTheCard: ImageBitmap? = null
        setContent {
            val asked = session
            val frame = rememberFirstFrame(asked) { loads += asked; frames.getValue(asked) }
            key(step) { shownByTheCard = frame }
        }
        waitForIdle()
        assertSame(frames["a"], shownByTheCard)

        step = 2; waitForIdle()
        assertSame(frames["a"], shownByTheCard)
        assertEquals(listOf("a"), loads)

        session = "b"; waitForIdle()
        assertSame(frames["b"], shownByTheCard)
        assertEquals(listOf("a", "b"), loads)
    }

    @Test fun aSessionWithNoFrameYetShowsNoneOfThePreviousOnes() = runComposeUiTest {
        var session by mutableStateOf("a")
        val first = ImageBitmap(4, 4)
        var shown: ImageBitmap? = null
        setContent {
            val asked = session
            shown = rememberFirstFrame(asked) { if (asked == "a") first else null }
        }
        waitForIdle()
        assertSame(first, shown)

        session = "b"; waitForIdle()
        assertNull(shown)
    }
}
