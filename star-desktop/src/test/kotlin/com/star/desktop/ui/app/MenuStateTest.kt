package com.star.desktop.ui.app

import com.star.proto.SequenceProgress
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals

/**
 * M12 / D9 of the parity plan: which menu items are on in which state is the gui's (`StarCommands.swift`): the single-key commands
 * (`menuHotkeysEnabled`) are off under the processing screen and while the horizon painter is open, Process Current Frame, Processing Settings
 * and the painter's own item only under the processing screen (`!isProcessingModalUp`), Cancel Processing only while a run is going, Render Video
 * not while a video is rendering. The `@ui` features `uiMenuCommandsIdle` and `uiMenuCommandsWhilePainting` hold both clients to the idle and the painting
 * states in the real apps; the states a feature cannot reach without a run (the processing screen up, a run going, a video rendering) are here.
 */
class MenuStateTest {
    private fun rules(s: MenuState) = listOf(s.hotkeys, s.notUnderModal, s.canCancel, s.canRenderVideo)

    @Test fun withoutASequenceNothingIsOn() {
        assertEquals(listOf(false, false, false, false), rules(MenuState(hasSession = false)))
        // even a run or a render that a closing sequence has left behind
        assertEquals(listOf(false, false, false, false), rules(MenuState(hasSession = false, processing = true)))
    }

    @Test fun idleEverythingIsOnButCancel() {
        assertEquals(listOf(true, true, false, true), rules(MenuState(hasSession = true)))
    }

    @Test fun paintingAHorizonTurnsTheSingleKeyCommandsOffAndNothingElse() {
        assertEquals(listOf(false, true, false, true), rules(MenuState(hasSession = true, paintingHorizon = true)))
    }

    @Test fun underTheProcessingScreenOnlyCancelStaysOn() {
        assertEquals(listOf(false, false, true, false), rules(MenuState(hasSession = true, modalUp = true, processing = true)))
    }

    @Test fun theReopenPanelTurnsTheSingleKeyCommandsOffUntilItIsClosed() {
        val panel = SequenceProgress.getDefaultInstance()
        val up = MenuState(hasSession = true, modalUp = menuModalUp(false, panel))
        assertEquals(listOf(false, false, false, false), rules(up))
        val closed = MenuState(hasSession = true, modalUp = menuModalUp(false, null))
        assertEquals(listOf(true, true, false, true), rules(closed))
        assertEquals(true, menuModalUp(true, null))
    }

    /** `AppViewModel` cannot be built in a unit test, so that both ways of making the menus ask about the panel is read from the source. */
    @Test fun bothMenuBuildersCountTheReopenPanel() {
        val path = "star-desktop/src/main/kotlin/com/star/desktop/ui/app/StarMenuBar.kt"
        val menu = listOf(File(path), File("../$path")).first { it.isFile }.readText()
        val calls = menu.lines().filter { it.trim().startsWith("modalUp = menuModalUp(") && it.contains("app.sequenceProgress") }
        assertEquals(2, calls.size)
    }

    @Test fun aDialogTurnsOffTheSingleKeyCommandsAndThePaintersItemAndNothingElse() {
        val idle = MenuState(hasSession = true)
        val dialog = MenuState(hasSession = true, dialogUp = true)
        assertEquals(listOf(true, true), listOf(idle.hotkeys, idle.horizonPainterItem))
        assertEquals(listOf(false, false), listOf(dialog.hotkeys, dialog.horizonPainterItem))
        assertEquals(listOf(idle.notUnderModal, idle.canCancel, idle.canReprocessFrame, idle.canRenderVideo, idle.canOpenWorkingFileWindows),
                     listOf(dialog.notUnderModal, dialog.canCancel, dialog.canReprocessFrame, dialog.canRenderVideo, dialog.canOpenWorkingFileWindows))
    }

    @Test fun thePaintersItemStaysOnWhilePaintingSinceItClosesThePainter() {
        assertEquals(true, MenuState(hasSession = true, paintingHorizon = true).horizonPainterItem)
    }

    @Test fun aRunGoingMakesCancelAvailableAndNothingElseDifferent() {
        assertEquals(listOf(true, true, true, true), rules(MenuState(hasSession = true, processing = true)))
    }

    @Test fun aRunGoingTurnsReprocessingOneFrameOff() {
        assertEquals(true, MenuState(hasSession = true).canReprocessFrame)
        assertEquals(false, MenuState(hasSession = true, processing = true).canReprocessFrame)
        assertEquals(false, MenuState(hasSession = true, modalUp = true, processing = true).canReprocessFrame)
        assertEquals(false, MenuState(hasSession = false).canReprocessFrame)
    }

    @Test fun aVideoRenderingMakesRenderVideoUnavailableAndNothingElseDifferent() {
        assertEquals(listOf(true, true, false, false), rules(MenuState(hasSession = true, renderingVideo = true)))
    }

    /** #4561: Render This Frame and the one-frame decision tree write at once, and a run writes the frames itself. */
    @Test fun aRunGoingTurnsRenderThisFrameOff() {
        assertEquals(true, MenuState(hasSession = true).canWriteOneFrame)
        assertEquals(false, MenuState(hasSession = true, processing = true).canWriteOneFrame)
        assertEquals(false, MenuState(hasSession = true, paintingHorizon = true).canWriteOneFrame)
        assertEquals(false, MenuState(hasSession = false).canWriteOneFrame)
        val path = "star-desktop/src/main/kotlin/com/star/desktop/ui/app/StarMenuBar.kt"
        val menu = listOf(File(path), File("../$path")).first { it.isFile }.readText()
        val item = menu.lines().single { it.contains("Item(localized(\"ui.render_this_frame\")") }
        assertEquals(true, "enabled = state.canWriteOneFrame" in item)
    }
}
