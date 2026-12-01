package com.star.desktop.ui.dialogs

import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** #1511: hover outlines a picture choice; focus does so only after a key was pressed. */
class PictureChoiceOutlineTest {
    @Test
    fun nothingOutlinedOnFirstAppearance() {
        assertFalse(pictureChoiceOutlineVisible(hovered = false, focused = true, keyboardNavigated = false))
        assertFalse(pictureChoiceOutlineVisible(hovered = false, focused = false, keyboardNavigated = false))
    }

    @Test
    fun hoverOutlines() {
        assertTrue(pictureChoiceOutlineVisible(hovered = true, focused = false, keyboardNavigated = false))
    }

    @Test
    fun focusOutlinesAfterKeyboardNavigation() {
        assertTrue(pictureChoiceOutlineVisible(hovered = false, focused = true, keyboardNavigated = true))
    }
}
