package com.star.desktop.ui.app

import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.runComposeUiTest
import androidx.compose.ui.unit.dp
import com.star.desktop.data.EngineHorizonSubmissionRepository
import com.star.desktop.data.ExportRepository
import com.star.desktop.data.FrameRepository
import com.star.desktop.data.HorizonRepository
import com.star.desktop.data.ImageCache
import com.star.desktop.data.OutlierRepository
import com.star.desktop.data.ProcessingRepository
import com.star.desktop.domain.CleanupPrompt
import com.star.desktop.domain.CloseAction
import com.star.desktop.domain.CloseConfirmation
import com.star.desktop.domain.DownloadVideoModel
import com.star.desktop.domain.HorizonSave
import com.star.desktop.domain.HorizonSubmissionDialogModel
import com.star.desktop.domain.HorizonSubmissionRequest
import com.star.desktop.domain.WarningState
import com.star.desktop.engine.EngineState
import com.star.desktop.ui.sequence.SequenceViewModel
import com.star.proto.SequenceProgress
import com.star.proto.SessionInfo
import com.star.proto.Warning
import java.io.File
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout

/** No single-key hotkey acts while a dialog is up, and all of them work again once the last one closes. */
class DialogHotkeysTest {
    private val home = Files.createTempDirectory("star-dialog-keys").toFile()
    private val realHome = System.getProperty("user.home")
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    @BeforeTest fun setUp() { System.setProperty("user.home", home.absolutePath) }

    @AfterTest fun tearDown() {
        scope.cancel()
        System.setProperty("user.home", realHome)
        home.deleteRecursively()
    }

    private fun sequence(): SequenceViewModel {
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(10).setImageWidth(100).setImageHeight(100).build()
        return SequenceViewModel(
            scope, info, FrameRepository { null }, ProcessingRepository(scope) { null }, OutlierRepository { null },
            ImageCache(), ExportRepository { null }, HorizonRepository { null },
        )
    }

    /** An app with a sequence open and no dialog: the engine is missing, and its screen is dismissed before the sequence goes up. */
    private fun app(svm: SequenceViewModel): AppViewModel {
        val app = AppViewModel(scope, releaseCheck = { null }, engine = EngineState(scope, resolveBinary = { error("no stard") }))
        runBlocking { withTimeout(10_000) { app.engineDown.first { it != null } } }
        app.dismissEngineDown()
        set(app, "_screen", AppScreen.Sequence(svm))
        return app
    }

    /** The flows are private: most of these dialogs are raised only by a run or an engine. */
    private fun set(owner: Any, name: String, value: Any?) {
        val field = owner.javaClass.getDeclaredField(name).apply { isAccessible = true }
        @Suppress("UNCHECKED_CAST")
        (field.get(owner) as MutableStateFlow<Any?>).value = value
    }

    @Test fun everyDialogsFlowTurnsTheHotkeysOffAndClosingItTurnsThemOn() {
        val svm = sequence()
        val app = app(svm)
        val save = HorizonSave(0, true, listOf(10, 10), 2, 20)
        val submission = HorizonSubmissionDialogModel(
            scope, HorizonSubmissionRequest(save, 0, null, listOf(save)), true, "s", EngineHorizonSubmissionRepository { null },
        )
        val download = DownloadVideoModel(scope, "", { _, _ -> emptyFlow() }, {})

        class Raise(val name: String, val owner: Any, val field: String, val up: Any?, val down: Any?)
        val dialogs = listOf(
            Raise("processing settings", app, "_showSettings", true, false),
            Raise("custom limits", app, "_showCustomLimits", true, false),
            Raise("preferences", app, "_showPreferences", true, false),
            Raise("render video", app, "_showRenderVideo", true, false),
            Raise("video import", app, "_pendingVideo", "v.mp4", null),
            Raise("video download", app, "_downloadVideo", download, null),
            Raise("sequence location", app, "_pendingSequence", "dir", null),
            Raise("info", app, "_showInfoDialog", true, false),
            Raise("horizon submission question", app.horizonSubmissionQuestion, "_showing", true, false),
            Raise("horizon submission dialog", app.horizonSubmission, "_dialog", submission, null),
            Raise("startup questions", app, "_startupStep", StartupStep.HORIZON, null),
            Raise("re-open progress", app, "_sequenceProgress", SequenceProgress.getDefaultInstance(), null),
            Raise("delete working files", app, "_cleanupPrompt", CleanupPrompt("v", 1, false), null),
            Raise("pre-processing prompt", app, "_showPreRenderPrompt", true, false),
            Raise("post-processing prompt", app, "_showPostRenderPrompt", true, false),
            Raise("close confirmation", app, "_closeConfirmation", CloseConfirmation(CloseAction.QUIT, "w"), null),
            Raise("sequence in use", app, "_sequenceInUse", AppViewModel.SequenceInUseNotice("cli") {}, null),
            Raise("critical warning", app, "_warningState", WarningState(critical = Warning.getDefaultInstance()), WarningState()),
            Raise("engine down", app, "_engineDown", "gone", null),
            Raise("error", app, "_error", "no", null),
            Raise("processing screen", svm, "_showProcessingModal", true, false),
            Raise("change frame", svm, "_pendingHorizonFrameChange", 1, null),
            Raise("multi-choice", svm, "_multiChoice", SequenceViewModel.MultiChoiceTarget(0, 1, true), null),
            Raise("multi-select", svm, "_multiSelect", SequenceViewModel.RectSelection(0f, 0f, 1f, 1f), null),
            Raise("refinement prompt", svm, "_refinementPrompt", SequenceViewModel.RefinementPrompt(1, 1), null),
            Raise("tool help", svm, "_toolHelpShowing", true, false),
            Raise("change mode", svm, "_changeModeShowing", true, false),
        )

        fun toolItem() = starMenusNow(app).flatMap { it.entries }.filterIsInstance<MenuEntry.Command>()
            .first { it.shortcut?.toString() == androidx.compose.ui.input.key.KeyShortcut(Key.One).toString() }

        for (dialog in dialogs) {
            assertFalse(app.dialogUp(), "before ${dialog.name}")
            set(dialog.owner, dialog.field, dialog.up)
            assertTrue(app.dialogUp(), dialog.name)
            assertFalse(toolItem().enabled, "the menu under ${dialog.name}")
            set(dialog.owner, dialog.field, dialog.down)
            assertFalse(app.dialogUp(), "after ${dialog.name}")
            assertTrue(toolItem().enabled, "the menu after ${dialog.name}")
        }
        // the help request, which the app itself makes
        app.openHelpDialog()
        assertTrue(app.dialogUp(), "help request")
    }

    @Test fun bannersAreNotDialogsAndNeitherIsThePainter() {
        val svm = sequence()
        val app = app(svm)
        app.report(Warning.newBuilder().setKind("k").setSeverity("warning").setTitle("t").build())
        assertFalse(app.dialogUp())
        set(svm, "_horizonPaintMode", true)
        assertFalse(app.dialogUp())
        // still owed, and not on screen over the painter
        set(svm, "_refinementPrompt", SequenceViewModel.RefinementPrompt(1, 1))
        assertFalse(app.dialogUp())
    }

    @OptIn(ExperimentalTestApi::class, ExperimentalComposeUiApi::class)
    @Test fun theWindowsKeysDoNothingUnderADialogAndAreNotConsumed() = runComposeUiTest {
        val svm = sequence()
        val app = app(svm)
        val focus = FocusRequester()
        val unconsumed = mutableListOf<Key>()
        setContent {
            // The outer box sees what the handler did not take.
            Box(Modifier.onKeyEvent { if (it.type == KeyEventType.KeyDown) unconsumed += it.key; true }) {
                Box(Modifier.size(10.dp).testTag("host").focusRequester(focus).onKeyEvent { handleGlobalKey(it, app) }.focusable())
            }
        }
        runOnIdle { focus.requestFocus() }
        val keys = listOf(
            Key.DirectionRight, Key.DirectionLeft, Key.MoveEnd, Key.MoveHome, Key.B, Key.F, Key.Z, Key.X, Key.W, Key.Tab, Key.D,
        )
        fun press(key: Key) {
            onNodeWithTag("host").performKeyInput { pressKey(key) }
            waitForIdle()
        }

        set(app, "_startupStep", StartupStep.HORIZON)
        keys.forEach(::press)
        assertEquals(keys, unconsumed)
        assertEquals(0, svm.currentIndex.value)
        assertTrue(svm.leftPanelShowing.value && svm.rightPanelShowing.value)
        assertFalse(svm.isPlaying.value)

        set(app, "_startupStep", null)
        unconsumed.clear()
        press(Key.DirectionRight)
        assertEquals(1, svm.currentIndex.value)
        press(Key.MoveEnd)
        assertEquals(9, svm.currentIndex.value)
        press(Key.Tab)
        assertFalse(svm.leftPanelShowing.value || svm.rightPanelShowing.value)
        assertTrue(unconsumed.isEmpty(), "$unconsumed")
    }

    private fun source(name: String): String {
        val path = "star-desktop/src/main/kotlin/com/star/desktop/ui/$name"
        return listOf(File(path), File("../$path")).first { it.isFile }.readText()
    }

    /**
     * Every dialog composed in these files. A new one fails this until it is counted in `dialogSources` and listed here, or listed as
     * exempt with its reason.
     */
    @Test fun everyDialogComposedIsKnown() {
        val counted = mapOf(
            "app/StarApp.kt" to setOf(
                "ProcessingModal", "ProcessingSettingsDialog", "ResourceCustomLimitsDialog", "PreferencesDialog", "RenderVideoDialog",
                "VideoImportDialog", "DownloadVideoDialog", "SequenceLocationDialog", "InfoDialog", "HelpDialog", "StartupPrompts",
                "SequenceProgressDialog", "DeleteIntermediateDialog", "PreRenderOptionsDialog", "PreProcessingRenderPrompt",
                "PostProcessingRenderPrompt", "ConfirmHorizonFrameChange", "HorizonSubmissionPromptDialog",
                "HorizonSubmissionQuestionDialog", "SequenceInUseDialog", "ConfirmCloseOverlay", "CriticalWarningDialog", "EngineDownOverlay", "ErrorOverlay",
            ),
            "sequence/SequenceScreen.kt" to setOf("HorizonRefinementPrompt", "MultiChoiceSheet", "MultiSelectSheet"),
            "sequence/RightPanel.kt" to setOf("ToolHelpDialog", "ChangeProcessingModeDialog"),
        )
        val exempt = mapOf(
            "app/StarApp.kt" to setOf(
                "NewReleaseDialog", // the start screen's, where there is no sequence and no hotkey
                "QuittingOverlay",  // Main.kt has turned the keys and menus off
                "PromptCard",       // what the counted prompts in this file are drawn on
            ),
        )
        val call = Regex("""\b(PromptCard|Popup|Confirm\w+|[A-Z]\w*(?:Dialog|Overlay|Sheet|Modal|Prompt|Prompts|Card|Options))\(""")
        for ((file, names) in counted) {
            val composed = source(file).lines()
                .map { it.trim() }
                .filterNot { it.startsWith("//") || it.startsWith("*") || it.startsWith("/*") || it.contains("fun ") }
                .flatMap { line -> call.findAll(line).map { it.groupValues[1] } }
                .toSet()
            assertEquals((names + exempt[file].orEmpty()).sorted(), composed.sorted(), file)
        }
    }

    @Test fun theRightPanelsDialogsAreMirroredWhereTheRuleReadsThem() {
        val panel = source("sequence/RightPanel.kt")
        assertTrue(panel.contains("vm.setToolHelpShowing(showToolHelp)"))
        assertTrue(panel.contains("vm.setChangeModeShowing(showChangeMode)"))
        assertTrue(source("app/KeyHandling.kt").contains("if (app.dialogUp()) return false"))
    }
}
