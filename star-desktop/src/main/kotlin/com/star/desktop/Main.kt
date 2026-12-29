package com.star.desktop

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.star.desktop.ui.dialogs.LocalWindowShowing
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.application
import androidx.compose.ui.window.rememberWindowState
import com.star.desktop.ui.app.AppViewModel
import com.star.desktop.ui.app.SecondaryWindow
import com.star.desktop.ui.app.SecondaryWindowContent
import com.star.desktop.ui.app.StarApp
import com.star.desktop.ui.app.StarMenuBar
import com.star.desktop.ui.app.StatusTray
import com.star.desktop.ui.app.handleGlobalKey
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import com.star.desktop.i18n.localized
import com.star.desktop.util.DesktopOs

/**
 * Compose application entry point. The headless engine smoke harness lives in
 * `com.star.desktop.tools.SmokeHarness` (run via `./gradlew smoke`).
 *
 * `--self-test` runs [com.star.desktop.tools.EngineSelfTest] instead of the UI: the installed
 * launcher, its JVM options and its bundled engine, checked end to end with no window.
 */
fun main(args: Array<String>) {
    // First, before AWT starts: the JVM reads this property once, when the toolkit comes up.
    applyMacDarkAppearance(System.getProperty("os.name"))
    if (args.firstOrNull() == "--self-test") {
        kotlin.system.exitProcess(com.star.desktop.tools.EngineSelfTest.run(args.drop(1)))
    }
    runApp(args)
}

/**
 * On macOS, AWT draws its own dialogs (the `FileDialog` pickers, window title bars, the tray menu) in the
 * system appearance, which is white on a Light-mode Mac. star is dark only, so ask the JVM for the dark
 * appearance. Other systems have no such property and are left alone.
 */
internal fun applyMacDarkAppearance(osName: String, setProperty: (String, String) -> Unit = { k, v -> System.setProperty(k, v) }) {
    if (DesktopOs.of(osName) == DesktopOs.MAC) {
        setProperty("apple.awt.application.appearance", "NSAppearanceNameDarkAqua")
    }
}

private fun runApp(args: Array<String>) = application {
    // App-lifetime scope for the root view model (engine, repositories, progress streams).
    var vmForErrors: AppViewModel? = null
    val appScope = remember {
        CoroutineScope(SupervisorJob() + Dispatchers.Default + com.star.desktop.util.coroutineErrorHandler { vmForErrors?.report(it.message ?: it.toString()) })
    }
    // Dev convenience: `./gradlew run --args="/path/to/seq"` opens it on launch.
    // Dev arg form: "<path>", "<path>::<mode>", or "<path>::<mode>::<frame>" (mode = edit/scrub/grid).
    // The "::" separator avoids Gradle's --args splitting a space into a separate task argument.
    val parts = args.firstOrNull()?.split("::") ?: emptyList()
    val openPath = parts.getOrNull(0)?.ifBlank { null }
    val openMode = parts.getOrNull(1)?.ifBlank { null }
    val openFrame = parts.getOrNull(2)?.toIntOrNull()
    val vm = remember { AppViewModel(appScope, autoOpenPath = openPath, autoMode = openMode, autoFrame = openFrame, resumeHorizonUploads = true) }
    vmForErrors = vm
    vm.onQuit = ::exitApplication
    // Cmd-Q (and Quit in the app menu) on a Mac would exit at once; it goes through the same question as the window's close button.
    LaunchedEffect(vm) {
        val _ = runCatching {
            if (java.awt.Desktop.isDesktopSupported() && java.awt.Desktop.getDesktop().isSupported(java.awt.Desktop.Action.APP_QUIT_HANDLER)) {
                java.awt.Desktop.getDesktop().setQuitHandler { _, response ->
                    response.cancelQuit()
                    vm.requestQuit()
                }
            }
        }
    }
    // Preferences… in a Mac's app menu (and Cmd-,) is the system's item, which asks the application to open its preferences.
    LaunchedEffect(vm) {
        val _ = runCatching {
            if (java.awt.Desktop.isDesktopSupported() && java.awt.Desktop.getDesktop().isSupported(java.awt.Desktop.Action.APP_PREFERENCES)) {
                java.awt.Desktop.getDesktop().setPreferencesHandler { vm.openPreferences() }
            }
        }
    }
    // The sequence's folder in the title while one is open; the screen is what says whether it is, the session what it is called.
    val mainScreen by vm.screen.collectAsState()
    val openSession by vm.sessions.session.collectAsState()
    val mainTitle = com.star.desktop.domain.WindowTitle.of(
        if (mainScreen is com.star.desktop.ui.app.AppScreen.Sequence) openSession?.config?.imageSequenceDirname else null,
    )
    // A Mac's window closes and the app stays (the gui's behaviour, D10); the Dock icon, or the app coming to the front, shows it again.
    val mainVisible by vm.mainWindowVisible.collectAsState()
    LaunchedEffect(vm) {
        val _ = runCatching {
            val desktop = java.awt.Desktop.getDesktop()
            if (java.awt.Desktop.isDesktopSupported() && desktop.isSupported(java.awt.Desktop.Action.APP_EVENT_REOPENED)) {
                desktop.addAppEventListener(object : java.awt.desktop.AppReopenedListener {
                    override fun appReopened(e: java.awt.desktop.AppReopenedEvent) { vm.reopenMainWindow() }
                })
            }
            if (java.awt.Desktop.isDesktopSupported() && desktop.isSupported(java.awt.Desktop.Action.APP_EVENT_FOREGROUND)) {
                desktop.addAppEventListener(object : java.awt.desktop.AppForegroundListener {
                    override fun appRaisedToForeground(e: java.awt.desktop.AppForegroundEvent) { vm.reopenMainWindow() }
                    override fun appMovedToBackground(e: java.awt.desktop.AppForegroundEvent) {}
                })
            }
        }
    }
    val quitting by vm.quitting.collectAsState()
    val mainState = rememberWindowState(size = DpSize(1280.dp, 800.dp))
    // Cmd-H on a Mac hides every window without telling Compose; the processing screen's flipbook stops for it too.
    var appHidden by remember { mutableStateOf(false) }
    LaunchedEffect(vm) {
        val _ = runCatching {
            val desktop = java.awt.Desktop.getDesktop()
            if (java.awt.Desktop.isDesktopSupported() && desktop.isSupported(java.awt.Desktop.Action.APP_EVENT_HIDDEN)) {
                desktop.addAppEventListener(object : java.awt.desktop.AppHiddenListener {
                    override fun appHidden(e: java.awt.desktop.AppHiddenEvent) { appHidden = true }
                    override fun appUnhidden(e: java.awt.desktop.AppHiddenEvent) { appHidden = false }
                })
            }
        }
    }
    Window(
        visible = mainVisible,
        onCloseRequest = vm::requestCloseWindow,
        title = mainTitle,
        state = mainState,
        onPreviewKeyEvent = { vm.quitting.value }, // no input once quitting
        onKeyEvent = { handleGlobalKey(it, vm) },
    ) {
        if (!quitting) StarMenuBar(vm)
        // Fallback for the tray icon's finished/failed badge where the tray gives no mouse events: looking at the main window clears it too.
        androidx.compose.runtime.DisposableEffect(window) {
            val l = object : java.awt.event.WindowAdapter() {
                override fun windowGainedFocus(e: java.awt.event.WindowEvent) = vm.menuOpened()
            }
            window.addWindowFocusListener(l)
            onDispose { window.removeWindowFocusListener(l) }
        }
        CompositionLocalProvider(LocalWindowShowing provides (mainVisible && !mainState.isMinimized && !appHidden)) {
            StarApp(vm)
        }
    }

    // The tray icon: live run status, readable from any app (the gui's menu-bar wand).
    StatusTray(vm)

    // Secondary Outlier table window (macOS multi-window behavior), toggled from the Window menu.
    val showOutlier by vm.showOutlierWindow.collectAsState()
    val screen by vm.screen.collectAsState()
    // Null once quitting, so the windows about the sequence go: nothing takes input then.
    val svm = (screen as? com.star.desktop.ui.app.AppScreen.Sequence)?.vm?.takeUnless { quitting }
    if (showOutlier && svm != null) {
        // The window follows the frame: its title names the frame its table lists (the same function the Gherkin runner reads).
        val listed by svm.infoRows.collectAsState()
        val looking by svm.restingIndex.collectAsState()
        val windowState = rememberWindowState(size = SecondaryWindow.OUTLIER.size)
        Window(
            onCloseRequest = vm::closeOutlierWindow,
            title = com.star.desktop.ui.windows.outlierWindowTitle(listed?.frameIndex, looking),
            state = windowState,
        ) {
            // The menu and its shortcuts follow the focused window, as the macOS menu bar does (M9).
            StarMenuBar(vm)
            CompositionLocalProvider(LocalWindowShowing provides (!windowState.isMinimized && !appHidden)) {
                SecondaryWindowContent(SecondaryWindow.OUTLIER, vm, svm)
            }
        }
    }

    // The Blob Processing window (a developer tool): the steps each detection type takes a frame's blobs through.
    val showBlob by vm.showBlobWindow.collectAsState()
    if (showBlob && !quitting) {
        val windowState = rememberWindowState(size = SecondaryWindow.BLOB.size)
        Window(
            onCloseRequest = vm::closeBlobWindow,
            title = localized("ui.star_blob_processing"),
            state = windowState,
        ) {
            // The menu and its shortcuts follow the focused window, as the macOS menu bar does (M9).
            StarMenuBar(vm)
            CompositionLocalProvider(LocalWindowShowing provides (!windowState.isMinimized && !appHidden)) {
                SecondaryWindowContent(SecondaryWindow.BLOB, vm, svm)
            }
        }
    }

    // The Debug window: the log, live. Open from the Window menu on any screen, since an engine that will not start is the time it is wanted.
    val showDebug by vm.showDebugWindow.collectAsState()
    if (showDebug && !quitting) {
        val windowState = rememberWindowState(size = SecondaryWindow.DEBUG.size)
        Window(
            onCloseRequest = vm::closeDebugWindow,
            title = localized("ui.star_debug"),
            state = windowState,
        ) {
            // The menu and its shortcuts follow the focused window, as the macOS menu bar does (M9).
            StarMenuBar(vm)
            CompositionLocalProvider(LocalWindowShowing provides (!windowState.isMinimized && !appHidden)) {
                SecondaryWindowContent(SecondaryWindow.DEBUG, vm, svm)
            }
        }
    }

    // Secondary Alignment diagnostics window.
    val showAlign by vm.showAlignmentWindow.collectAsState()
    if (showAlign && svm != null) {
        val windowState = rememberWindowState(size = SecondaryWindow.ALIGNMENT.size)
        Window(
            onCloseRequest = vm::closeAlignmentWindow,
            title = localized("ui.star_alignment_info"),
            state = windowState,
        ) {
            // The menu and its shortcuts follow the focused window, as the macOS menu bar does (M9).
            StarMenuBar(vm)
            CompositionLocalProvider(LocalWindowShowing provides (!windowState.isMinimized && !appHidden)) {
                SecondaryWindowContent(SecondaryWindow.ALIGNMENT, vm, svm)
            }
        }
    }
}
