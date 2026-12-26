package com.star.desktop.ui.initial

import java.awt.AWTEvent
import java.awt.Component
import java.awt.EventQueue
import java.awt.Frame
import java.awt.KeyboardFocusManager
import java.awt.Toolkit
import java.awt.Window
import java.awt.event.KeyEvent
import java.awt.event.MouseEvent
import java.awt.event.MouseWheelEvent
import java.awt.event.WindowEvent
import kotlin.concurrent.thread
import androidx.compose.ui.awt.ComposeDialog
import androidx.compose.ui.awt.ComposeWindow

/**
 * Whether [event] is the user acting on a window, which must not happen while a picker is open. Mouse events are matched by exact class:
 * the AWT's own drag-and-drop event is a `MouseEvent` subclass, and swallowing it can hang a drag.
 */
internal fun isUserInput(event: AWTEvent): Boolean =
    event is KeyEvent || event is MouseWheelEvent || event.javaClass == MouseEvent::class.java ||
        event.id == WindowEvent.WINDOW_CLOSING

/** The event queue while a picker is open: everything is dispatched as usual except the user's input. */
private class InputBlockingQueue : EventQueue() {
    override fun dispatchEvent(event: AWTEvent) {
        if (!isUserInput(event)) super.dispatchEvent(event)
    }

    fun remove() = pop()
}

/**
 * Runs [work], which waits on a dialog in another process, without freezing star's windows. Called on the event thread, it runs [work] on
 * another thread and pumps events in a secondary loop until it returns, so windows keep painting and progress keeps moving; input and
 * window closing are dropped meanwhile, as under a modal dialog. Off the event thread it just runs [work].
 */
internal fun <T> keepingTheWindowAlive(work: () -> T): T {
    if (!EventQueue.isDispatchThread()) return work()
    val queue = InputBlockingQueue()
    Toolkit.getDefaultToolkit().systemEventQueue.push(queue)
    try {
        val loop = queue.createSecondaryLoop()
        var result: Result<T>? = null
        val worker = thread(name = "star-picker", isDaemon = true) {
            result = runCatching(work)
            // Runs only once something is pumping events again, so the loop cannot be asked to exit before it has been entered.
            EventQueue.invokeLater { loop.exit() }
        }
        loop.enter()
        worker.join() // Already finished, unless the loop could not be entered.
        return checkNotNull(result).getOrThrow()
    } finally {
        queue.remove()
    }
}

/**
 * The native handle of the window a picker should belong to, or null when there is none to be had: the `HWND` on Windows, the X11 id of
 * the top-level window on Linux. Call it on the event thread, before the picker opens.
 */
internal fun starWindowHandle(osName: String): Long? = runCatching {
    val window: Window? = KeyboardFocusManager.getCurrentKeyboardFocusManager().activeWindow
        ?: Frame.getFrames().firstOrNull { it.isShowing }
    when (folderPickerFor(osName)) {
        FolderPicker.WINDOWS_EXPLORER -> (window as? ComposeWindow)?.windowHandle ?: (window as? ComposeDialog)?.windowHandle
        FolderPicker.LINUX_NATIVE -> window?.let(::x11WindowId)
        else -> null
    }
}.getOrNull()?.takeIf { it != 0L }

/**
 * The X11 id of [window] itself. Compose's handle is its canvas, a child, which window managers ignore as a dialog's parent, so this asks
 * the AWT peer (`sun.awt.X11.XBaseWindow.getWindow`). Needs the `--add-opens` the build gives the app on Linux; throws without them.
 */
private fun x11WindowId(window: Window): Long? {
    val field = Component::class.java.getDeclaredField("peer").apply { isAccessible = true }
    val peer = field.get(window) ?: return null
    val getWindow = peer.javaClass.getMethod("getWindow").apply { isAccessible = true }
    return getWindow.invoke(peer) as? Long
}
