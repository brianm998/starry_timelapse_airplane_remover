package com.star.desktop.ui.sequence.edit

import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** Ctrl/Cmd+Z and Ctrl/Cmd+Shift+Z drive Undo and Redo in the painter; other modified keys stay someone else's. */
@OptIn(InternalComposeUiApi::class)
class PainterKeyActionTest {
    private fun key(k: Key, ctrl: Boolean = false, meta: Boolean = false, alt: Boolean = false, shift: Boolean = false, type: KeyEventType = KeyEventType.KeyDown) =
        KeyEvent(k, type, isCtrlPressed = ctrl, isMetaPressed = meta, isAltPressed = alt, isShiftPressed = shift)

    @Test fun ctrlAndCmdZUndo() {
        assertEquals(HorizonPainterKey.UNDO, painterKeyAction(key(Key.Z, ctrl = true)))
        assertEquals(HorizonPainterKey.UNDO, painterKeyAction(key(Key.Z, meta = true)))
    }

    @Test fun shiftedZRedoes() {
        assertEquals(HorizonPainterKey.REDO, painterKeyAction(key(Key.Z, ctrl = true, shift = true)))
        assertEquals(HorizonPainterKey.REDO, painterKeyAction(key(Key.Z, meta = true, shift = true)))
    }

    @Test fun otherModifiedKeysAreStillIgnored() {
        assertNull(painterKeyAction(key(Key.R, ctrl = true)))
        assertNull(painterKeyAction(key(Key.P, meta = true)))
        assertNull(painterKeyAction(key(Key.Z, ctrl = true, alt = true)))
        assertNull(painterKeyAction(key(Key.Z)))            // a bare Z is not an action
        assertNull(painterKeyAction(key(Key.Z, ctrl = true, type = KeyEventType.KeyUp)))
    }
}
