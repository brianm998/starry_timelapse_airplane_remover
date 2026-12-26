package com.star.desktop.ui.initial

import java.awt.EventQueue
import java.awt.Toolkit
import java.awt.event.ComponentEvent
import java.awt.event.KeyEvent
import java.awt.event.MouseAdapter
import java.awt.event.MouseEvent
import java.awt.event.MouseWheelEvent
import java.awt.event.WindowEvent
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import javax.swing.JFrame
import javax.swing.JPanel
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * The Windows and Linux folder helpers against fakes: the event thread keeps running while one is open, input does not get through, and
 * the helper is given the window's handle. No helper is started and no window is shown.
 */
class FolderPickerHelperTest {
    private val chosen = FolderResult.Chosen(File("picked"))

    private val dialogs: List<Pair<String, (HelperRunner) -> FolderResult>> = listOf(
        "windows" to { run -> windowsFolderDialog("T", null, 42L, run) },
        "linux" to { run -> linuxFolderDialog("T", null, 42L, run) },
    )

    private fun CountDownLatch.arrives() = await(20, TimeUnit.SECONDS)

    /** Waits for everything posted so far to have been dispatched. */
    private fun drain() {
        val done = CountDownLatch(1)
        EventQueue.invokeLater { done.countDown() }
        assertTrue(done.arrives(), "the event thread is not pumping")
    }

    /** Opens [dialog] on the event thread with a helper that is held open while [whileHeld] runs, and returns what it came back with. */
    private fun holding(dialog: (HelperRunner) -> FolderResult, fail: Throwable? = null, whileHeld: () -> Unit): Result<FolderResult> {
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val returned = CountDownLatch(1)
        var result: Result<FolderResult>? = null
        EventQueue.invokeLater {
            result = runCatching {
                dialog { _, _ ->
                    started.countDown()
                    release.await(60, TimeUnit.SECONDS)
                    fail?.let { throw it }
                    chosen
                }
            }
            returned.countDown()
        }
        try {
            assertTrue(started.arrives(), "the helper never ran")
            whileHeld()
            assertEquals(1, returned.count, "the dialog returned while its helper was still open")
        } finally {
            release.countDown()
        }
        assertTrue(returned.arrives(), "the dialog never returned")
        return result!!
    }

    @Test
    fun anEventPostedWhileTheHelperIsOpenIsHandledBeforeItReturns() {
        for ((name, dialog) in dialogs) {
            val result = holding(dialog) { drain() }
            assertEquals(chosen, result.getOrThrow(), name)
        }
    }

    @Test
    fun inputDoesNotReachAWindowWhileAPickerIsOpenAndDoesAfterwards() {
        val panel = JPanel()
        val presses = AtomicInteger()
        panel.addMouseListener(object : MouseAdapter() {
            override fun mousePressed(e: MouseEvent) {
                presses.incrementAndGet()
            }
        })
        fun click() {
            val press = MouseEvent(panel, MouseEvent.MOUSE_PRESSED, 0, 0, 1, 1, 1, false, MouseEvent.BUTTON1)
            Toolkit.getDefaultToolkit().systemEventQueue.postEvent(press)
            drain()
        }
        var expected = 0
        for ((name, dialog) in dialogs) {
            for (fail in listOf(null, IllegalStateException("boom"))) {
                val result = holding(dialog, fail) {
                    click()
                    assertEquals(expected, presses.get(), "$name: a click got through")
                }
                assertEquals(fail?.message, result.exceptionOrNull()?.message, name)
                click()
                expected++
                assertEquals(expected, presses.get(), "$name: clicks still blocked afterwards")
            }
        }
    }

    // Posted key events only arrive at a focused, showing window, which a test has not got: the filter itself is asked.
    @Test
    fun keysAndTheWheelCountAsInput() {
        val panel = JPanel()
        assertTrue(isUserInput(KeyEvent(panel, KeyEvent.KEY_PRESSED, 0, KeyEvent.CTRL_DOWN_MASK, KeyEvent.VK_O, 'o')))
        assertTrue(isUserInput(MouseWheelEvent(panel, MouseEvent.MOUSE_WHEEL, 0, 0, 1, 1, 0, false, MouseWheelEvent.WHEEL_UNIT_SCROLL, 1, 1)))
        assertFalse(isUserInput(ComponentEvent(panel, ComponentEvent.COMPONENT_RESIZED)))
    }

    @Test
    fun closingTheWindowCountsAsInput() {
        // A JFrame that is never shown: only the event's source.
        if (java.awt.GraphicsEnvironment.isHeadless()) return
        val frame = JFrame()
        try {
            assertTrue(isUserInput(WindowEvent(frame, WindowEvent.WINDOW_CLOSING)))
            assertFalse(isUserInput(WindowEvent(frame, WindowEvent.WINDOW_ACTIVATED)))
        } finally {
            frame.dispose()
        }
    }

    @Test
    fun theLinuxHelpersAreGivenTheWindow() {
        assertEquals(listOf("zenity", "--file-selection", "--directory", "--title=T", "--modal", "--attach=42"), zenityCommand("T", null, 42L))
        val kdialog = kdialogCommand("T", File("/x"), 42L)
        assertEquals(listOf("kdialog", "--title", "T", "--attach", "42", "--getexistingdirectory", File("/x").absolutePath), kdialog)

        val commands = mutableListOf<List<String>>()
        linuxFolderDialog("T", null, 42L) { command, _ -> commands.add(command); chosen }
        assertEquals(listOf(zenityCommand("T", null, 42L)), commands)
    }

    @Test
    fun aHelperThatFailsWithAnOwnerIsTriedWithoutIt() {
        val commands = mutableListOf<List<String>>()
        val result = linuxFolderDialog("T", null, 42L) { command, _ ->
            commands.add(command)
            if (command.any { it.startsWith("--attach") }) FolderResult.Unavailable else chosen
        }
        assertEquals(chosen, result)
        assertEquals(listOf(zenityCommand("T", null, 42L), zenityCommand("T", null)), commands)

        commands.clear()
        linuxFolderDialog("T", null, 42L) { command, _ -> commands.add(command); FolderResult.Unavailable }
        assertEquals(
            listOf(zenityCommand("T", null, 42L), zenityCommand("T", null), kdialogCommand("T", null, 42L), kdialogCommand("T", null)),
            commands,
        )
    }

    @Test
    fun thePowerShellHelperIsGivenTheWindow() {
        fun ownerFor(handle: Long?): String? {
            var owner: String? = null
            windowsFolderDialog("T", null, handle) { _, env -> owner = env["STAR_OWNER"]; chosen }
            return owner
        }
        assertEquals("42", ownerFor(42L))
        assertEquals("", ownerFor(null))

        val script = javaClass.getResourceAsStream("/folder-picker.ps1")!!.use { it.readBytes().decodeToString() }
        assertTrue("\$env:STAR_OWNER" in script)
        assertTrue("dialog.Show(owner)" in script)
        assertFalse("Show(IntPtr.Zero)" in script)
    }

    @Test
    fun noOwnerAddsNothing() {
        assertFalse(zenityCommand("T", null).any { it.startsWith("--attach") || it == "--modal" })
        assertFalse("--attach" in kdialogCommand("T", null))
        assertNull(starWindowHandle("Mac OS X"))
    }
}
