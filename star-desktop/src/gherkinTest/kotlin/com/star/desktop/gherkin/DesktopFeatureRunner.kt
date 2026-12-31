package com.star.desktop.gherkin

import androidx.compose.foundation.focusable
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.MouseButton
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.performMouseInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.ComposeTimeoutException
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasScrollToIndexAction
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isEnabled
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.printToString
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.runDesktopComposeUiTest
import com.google.gson.Gson
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import com.star.desktop.gherkin.generated.StepAction
import com.star.desktop.ui.app.AppScreen
import com.star.desktop.ui.app.AppViewModel
import com.star.desktop.ui.app.MenuEntry
import com.star.desktop.ui.app.SecondaryWindow
import com.star.desktop.ui.app.SecondaryWindowContent
import com.star.desktop.ui.app.StarApp
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.size
import androidx.compose.ui.layout.layout
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.graphics.toAwtImage
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.captureToImage
import com.star.desktop.ui.app.menuCommandFor
import com.star.desktop.ui.app.starMenusNow
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import java.io.File
import java.nio.file.Files
import com.star.desktop.domain.FrameFormatChoice
import com.star.desktop.domain.FrameStateCounts
import com.star.desktop.domain.RenderState
import com.star.desktop.ui.dialogs.FREE_SPACE_READ_ONCE
import com.star.desktop.ui.dialogs.VideoImportDialog
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.hours

/**
 * Runs a generated [Feature] against the real Compose root ([StarApp]) with a real `stard`, offscreen
 * (`java.awt.headless=true`, set by the `gherkinTest` Gradle task: no Xvfb). The step vocabulary is
 * [StepAction]; every case has to appear in [methodMap] or the run fails naming what is implemented.
 */
@OptIn(ExperimentalTestApi::class)
class DesktopFeatureRunner {
    class RunnerError(message: String) : AssertionError(message)

    private lateinit var scratch: File
    private lateinit var feature: Feature
    private lateinit var sequenceCopy: File       // what was opened: a sequence directory, or a video file
    private lateinit var inputFrames: File        // the frames star processes (the decoded ones, for a video)
    private var sourceVideo: File? = null
    private var vm: AppViewModel? = null
    private var scope: CoroutineScope? = null
    private var completeFrames = -1
    private var rendersVideo = false

    /** What the step being run was given for its inline arguments (`I click "<id>"`). */
    private var args: List<String> = emptyList()

    // The setting steps, applied as the startup prompts when the sequence opens (the generator makes them precede the open step).
    private var horizon: Boolean? = null
    private var moving: Boolean? = null
    private var clean: String? = null            // auto | selective | autoSelective, the validator's spelling

    private val methodMap: Map<StepAction, (ComposeUiTest) -> Unit> = mapOf(
        StepAction.HORIZON_YES to { horizon = true },
        StepAction.HORIZON_NO to { horizon = false },
        StepAction.CAMERA_STATIC to { moving = false },
        StepAction.CAMERA_MOVING to { moving = true },
        StepAction.CLEAN_AUTO to { clean = "auto" },
        StepAction.CLEAN_SELECTIVE to { clean = "selective" },
        StepAction.CLEAN_AUTO_SELECTIVE to { clean = "autoSelective" },
        StepAction.OPEN_SEQUENCE to ::openSequence,
        StepAction.IMPORT_VIDEO to { t -> importVideo(t) },
        StepAction.IMPORT_VIDEO_BACKGROUND to { t -> importVideo(t, inBackground = true) },
        StepAction.PROCESS_EVERY_FRAME to ::processEveryFrame,
        StepAction.RENDER_OUTPUT_VIDEO to ::renderOutputVideo,
        StepAction.USED_REQUESTED_SETTINGS to ::usedRequestedSettings,
        StepAction.EVERY_FRAME_OUTPUT to ::everyFrameOutput,
        StepAction.OUTPUT_KEEPS_FORMAT to ::outputKeepsFormat,
        StepAction.PROCESSED_AUTO to { processedIn("auto") },
        StepAction.PROCESSED_SELECTIVE to { processedIn("selective") },
        StepAction.PROCESSED_AUTO_SELECTIVE to { processedIn("autoSelective") },
        StepAction.OUTPUT_VIDEO_MATCHES to ::outputVideoMatches,
        StepAction.NO_PROBLEMS to ::noProblems,
        StepAction.AIRPLANES_REMOVED to { trailsRemoved("airplane") },
        StepAction.SATELLITES_REMOVED to { trailsRemoved("satellite") },
        StepAction.STARS_PRESERVED to { starsPreserved() },
        StepAction.NOTHING_ELSE_CHANGED to { nothingElseChanged() },
        // the @ui vocabulary
        StepAction.COPY_SEQUENCE to ::copySequenceStep,
        StepAction.OPEN_COPIED to { t -> openCopiedSequence(t) },
        StepAction.OPEN_COPIED_NO_QUESTIONS to { t -> openCopiedSequence(t, askingTheStartupQuestions = false) },
        StepAction.CLICK_ID to { t -> clickId(t, args[0]) },
        StepAction.COMMAND_CLICK_ID to { t -> clickWith(t, args[0], command = true) },
        StepAction.SHIFT_CLICK_ID to { t -> clickWith(t, args[0], shift = true) },
        StepAction.RIGHT_CLICK_ID to { t -> clickWith(t, args[0], right = true) },
        StepAction.PROCESSING_FINISHES to { t -> waitForProcessingToFinish(t) },
        StepAction.ID_SHOWN_AT_END to { t -> expectShownAtEndOfProcessing(t, args[0]) },
        StepAction.PROCESSING_STOPS to { t -> waitForProcessingToStop(t) },
        StepAction.PRESS_KEY to { t -> pressKey(t, args[0]) },
        StepAction.DRAG_AROUND to { t -> dragAround(t, args[0]) },
        StepAction.CLICK_LABEL to { t -> clickLabel(t, args[0]) },
        StepAction.WAIT to { t -> waitSeconds(t, args[0].toInt()) },
        StepAction.LARGE_WINDOW to { },   // the test host's window is large already (1400 by 1100 pixels)
        StepAction.ID_STILL_SAYS to { t -> expectStillSays(t, args[0], args[1]) },
        StepAction.ID_STOPS_SAYING to { t -> expectStopsSaying(t, args[0], args[1]) },
        StepAction.NOTE_SAYS to { t -> noteSays(t, args[0]) },
        StepAction.ID_SAYS_ONE_FEWER_THAN_NOTED to { t -> expectSaysOneFewer(t, args[0]) },
        StepAction.ID_STOPS_SAYING_NOTED to { t ->
            expectStopsSaying(t, args[0], notedSays ?: throw RunnerError("nothing noted: \"I note what \"${args[0]}\" says\" has to come first"))
        },
        StepAction.ID_SAYS_SOMETHING_WITH to { t -> expectSaysSomethingWith(t, args[0], args[1]) },
        StepAction.ID_SHOWN to { t -> expectShown(t, args[0], shown = true) },
        StepAction.ID_NOT_SHOWN to { t -> expectShown(t, args[0], shown = false) },
        StepAction.ID_ABOVE to { t -> expectAbove(t, args[0], args[1]) },
        StepAction.ID_SELECTED to { t -> expectSelected(t, args[0], selected = true) },
        StepAction.ID_NOT_SELECTED to { t -> expectSelected(t, args[0], selected = false) },
        StepAction.ID_ON to { t -> expectOn(t, args[0], on = true) },
        StepAction.ID_OFF to { t -> expectOn(t, args[0], on = false) },
        StepAction.ID_READS to { t -> expectReads(t, args[0], args[1]) },
        StepAction.ID_SAYS to { t -> expectSays(t, args[0], args[1]) },
        StepAction.TYPE_INTO to { t -> typeInto(t, args[0], args[1]) },
        StepAction.ID_HOLDS to { t -> expectHolds(t, args[0], args[1].toInt()) },
        StepAction.ID_ENABLED to { t -> expectEnabled(t, args[0], enabled = true) },
        StepAction.ID_DISABLED to { t -> expectEnabled(t, args[0], enabled = false) },
        StepAction.RENDERED_VIDEO_FRAMES to { t -> renderedVideoHasEveryFrame(t, args[0].toInt()) },
        StepAction.NO_VIDEO_LEFT to { t -> noVideoLeft(t) },
        StepAction.SLOW_ENCODER to { slowEncoder() },
        StepAction.SLOW_FRAMES to { slowFrames() },
        StepAction.PLANT_GROUPS to { plantGroups(args[0].toInt(), args[1].toInt()) },
        StepAction.HOLD_RUN to { holdRun() },
        StepAction.RELEASE_RUN to { t -> releaseRun(t) },
        StepAction.ID_FOCUSED to { t -> expectFocus(t, args[0], focused = true) },
        StepAction.ID_NOT_FOCUSED to { t -> expectFocus(t, args[0], focused = false) },
        StepAction.LANGUAGE_IS to { },   // read when the run starts
        // What the Compose test host has no AWT for. The menu bar and the secondary windows are AWT, so these steps work on what the app draws
        // them from: the menus as data (`starMenus`, which `StarMenuBar` draws and nothing else builds; `starMenusNow` reads them without composing) and the view model's window flags (which
        // `Main.kt` hangs each `Window` on, and `MainWindowsTest` reads it to hold it to).
        StepAction.APP_NO_SEQUENCE to ::startWithNoSequence,
        StepAction.PREFS_RECENTS to { seedRecents(args[0].toInt()) },
        StepAction.PREFS_LIST_RECENTS to { t -> expectRecents(t, args[0].toInt()) },
        StepAction.PREFS_FIXTURE to { seedPreferences(args[0]) },
        StepAction.PREFS_UNCHANGED to { expectPreferencesUnchanged(args[0]) },
        StepAction.PREFS_HAS_KEY to { t -> expectPreferencesKey(t, args[0]) },
        StepAction.PREFS_KEEPS_COPY to { t -> expectUndecodableCopy(t, args[0]) },
        StepAction.MENU_CHOOSE to { t -> chooseMenuCommand(t, args[0]) },
        StepAction.MENU_ENABLED to { t -> expectMenuCommand(t, args[0], enabled = true) },
        StepAction.MENU_DISABLED to { t -> expectMenuCommand(t, args[0], enabled = false) },
        StepAction.MENU_THERE to { t -> expectMenu(t, args[0], there = true) },
        StepAction.MENU_NOT_THERE to { t -> expectMenu(t, args[0], there = false) },
        StepAction.PROCESSED_COPY to { processedCopyStep() },
        StepAction.PLANT_RUN_MARKER to { plantRunMarker() },
        StepAction.OPEN_PROCESSED to { t -> openProcessedCopy(t) },
        StepAction.CONFIRM_CLOSE_IF_ASKED to { t -> confirmClosingIfAsked(t) },
        StepAction.WINDOW_OPEN to { t -> expectWindow(t, args[0], open = true) },
        StepAction.WINDOW_NOT_OPEN to { t -> expectWindow(t, args[0], open = false) },
        StepAction.WINDOW_TITLED to { t -> expectWindowTitled(t, args[0], args[1]) },
        StepAction.OPEN_PREFERENCES to { t -> openPreferences(t) },
        StepAction.OPEN_LOCATION_QUESTION to { t -> openCopiedSequenceAtItsLocationQuestion(t) },
        StepAction.OPEN_VIDEO_IMPORT to { t -> openVideoAtItsImportDialog(t) },
        StepAction.START_LONG_VIDEO_IMPORT to { t -> startLongVideoImport(t) },
        StepAction.VIDEO_FRAMES_EXTRACTING to { t -> expectVideoFramesBeingExtracted(t) },
        StepAction.VIDEO_FRAMES_GONE to { t -> expectVideoFramesGone(t) },
        StepAction.CHOOSER_ANSWERS_PROCESSED to { _ -> chooserAnswersWithProcessedCopy() },
        StepAction.OPEN_VIDEO_HELD to { t -> openVideoWithExtractionHeld(t) },
        StepAction.RELEASE_EXTRACTION to { t -> releaseExtraction(t) },
        StepAction.PAINT_BAND to { t -> paintBand(t, args[0]) },
        StepAction.SAVE_SCREENSHOT to { t -> saveScreenshot(t, args[0]) },
        StepAction.SAVE_WINDOW_SCREENSHOT to { t -> saveScreenshot(t, args[1], window = args[0]) },
    )

    private var watchdog: StepWatchdog? = null

    /**
     * The longest one step of a feature may run: past this it is hung, not slow. Every wait in a step has a deadline of its own that is
     * shorter (15 s to 10 min), and checks it from inside the wait; a step that never gets back to its wait is what this catches. Waits for
     * processing and the video render have the longest limits of their own, so they get those, plus a margin. `STAR_GHERKIN_STEP_HANG_SECONDS`
     * overrides it (a test of the watchdog itself).
     */
    private fun stepHangLimitMs(action: StepAction): Long {
        System.getenv("STAR_GHERKIN_STEP_HANG_SECONDS")?.toLongOrNull()?.let { return it * 1000 }
        return when (action) {
            StepAction.PROCESSING_FINISHES, StepAction.PROCESSING_STOPS, StepAction.ID_SHOWN_AT_END -> PROCESS_TIMEOUT_MS + HANG_MARGIN_MS
            StepAction.RENDER_OUTPUT_VIDEO -> RENDER_TIMEOUT_MS + HANG_MARGIN_MS
            else -> OPEN_TIMEOUT_MS + HANG_MARGIN_MS
        }
    }

    /**
     * Fails a feature whose step never returns. [enter] is called as each step starts; a daemon thread polls, and when one step has run past
     * its limit it prints `STEP HUNG: <step>` and every thread's stack (so the log says what the step was blocked in), interrupts the test
     * thread and, if that does nothing, ends the JVM, which Gradle reports as a failed test run so the job goes on to its next feature.
     */
    private fun allTags(n: androidx.compose.ui.semantics.SemanticsNode): List<String> =
        listOfNotNull(n.config.getOrNull(androidx.compose.ui.semantics.SemanticsProperties.TestTag)) + n.children.flatMap { allTags(it) }

    private class StepWatchdog(private val testThread: Thread) {
        @Volatile private var step = ""
        @Volatile private var limitMs = 0L
        @Volatile private var startedNs = 0L
        @Volatile private var stopped = false
        private val thread = Thread(::watch, "gherkin-step-watchdog").apply { isDaemon = true }

        /** The screen and visible test tags captured on the test thread before the current step; named in a RENDER WEDGE dump. */
        @Volatile var screen = ""

        fun start() = thread.start()
        fun stop() { stopped = true; thread.interrupt() }

        fun enter(name: String, limit: Long) {
            step = name
            limitMs = limit
            startedNs = System.nanoTime()
            lastPollNs = startedNs
        }

        /** When a `waitFor` condition last ran; a truly stuck render stops it (ticket #1578). */
        @Volatile private var lastPollNs = System.nanoTime()
        fun polled() { lastPollNs = System.nanoTime() }

        private fun watch() {
            while (!stopped) {
                try { Thread.sleep(POLL_MS) } catch (_: InterruptedException) { if (stopped) return }
                val name = step
                if (name.isEmpty()) continue
                if (renderWedged()) {
                    System.out.println("RENDER WEDGE: $name; ${screen.ifEmpty { "screen unknown" }}; plainArt=${com.star.desktop.ui.components.plainArt()}; plainPictures=${com.star.desktop.ui.components.plainPictures()}; a Skia draw (_nDrawPicture) has not returned for ${WEDGE_MS / 1000}s. Stacks of every thread:\n${allStacks()}\n${edtCpu()}\nprocessing.thumbnail bitmap: ${com.star.desktop.ui.dialogs.ProcessingThumbnailDebug.lastSize}")
                    System.out.flush()
                    System.err.flush()
                    try { Thread.sleep(3_000) } catch (_: InterruptedException) {}   // let Gradle's pipe deliver the dump before halt
                    Runtime.getRuntime().halt(1)
                }
                val ranMs = (System.nanoTime() - startedNs) / 1_000_000
                if (ranMs <= limitMs) continue
                System.out.println("STEP HUNG: $name after ${ranMs / 1000}s (limit ${limitMs / 1000}s). Stacks of every thread:\n${allStacks()}")
                System.out.flush()
                testThread.interrupt()
                try { Thread.sleep(GRACE_MS) } catch (_: InterruptedException) { if (stopped) return }
                if (stopped) return
                System.out.println("STEP HUNG: $name ignored the interrupt for ${GRACE_MS / 1000}s; ending the test JVM")
                System.out.flush()
                Runtime.getRuntime().halt(1)
            }
        }

        private var drawSinceNs = 0L

        /** True once the AWT event thread has been inside Skia's native draw at every poll for [WEDGE_MS] (a draw takes milliseconds; ticket #1566). */
        private fun renderWedged(): Boolean {
            val edt = Thread.getAllStackTraces().entries.firstOrNull { it.key.name.startsWith("AWT-EventQueue") }?.value
            val drawing = edt?.firstOrNull()?.let { it.methodName == "_nDrawPicture" } == true
            if (!drawing) { drawSinceNs = 0L; return false }
            val now = System.nanoTime()
            if (drawSinceNs == 0L) drawSinceNs = now
            // Slow draws that let the wait condition run between them are progress, not a wedge (#1578).
            if (lastPollNs > drawSinceNs) drawSinceNs = lastPollNs
            return (now - drawSinceNs) / 1_000_000 > WEDGE_MS
        }

        /** CPU seconds per thread of this JVM, so a pegged event thread shows apart from a parked one. */
        private fun edtCpu(): String = buildString {
            val mx = java.lang.management.ManagementFactory.getThreadMXBean()
            append("Thread CPU (s):\n")
            for (id in mx.allThreadIds) {
                val info = mx.getThreadInfo(id) ?: continue
                val ns = mx.getThreadCpuTime(id)
                if (ns > 1_000_000_000L) append("    ${info.threadName}: ${ns / 1_000_000_000}\n")
            }
        }

        private fun allStacks(): String = buildString {
            for ((t, frames) in Thread.getAllStackTraces().entries.sortedBy { it.key.name }) {
                append("\"${t.name}\" ${if (t.isDaemon) "daemon " else ""}prio=${t.priority} ${t.state}\n")
                frames.forEach { append("    at $it\n") }
                append('\n')
            }
        }

        private companion object {
            const val POLL_MS = 5_000L
            const val GRACE_MS = 20_000L
            const val WEDGE_MS = 120_000L
        }
    }

    fun run(feature: Feature) {
        this.feature = feature
        // The pre-processing prompt asks whether to render afterwards, which is where this client chooses it.
        rendersVideo = feature.steps.any { it.action == StepAction.RENDER_OUTPUT_VIDEO }
        readsWindowTitles = feature.steps.any { it.action == StepAction.WINDOW_TITLED }
        if (feature.steps.isEmpty()) throw RunnerError("feature \"${feature.name}\" has no steps: refusing to pass vacuously")
        // The client keeps its preferences in ~/.star.userprefs.json; a test must neither read nor write the real one.
        // a @ui feature may compare what the app says with the English catalogue
        // and may show the start screen, which would otherwise spawn ffmpeg for its video background
        if ("@ui" in feature.tags) {
            // English, unless the feature says `the language is "<code>"`
            com.star.desktop.i18n.Strings.setOverride(feature.steps.firstOrNull { it.action == StepAction.LANGUAGE_IS }?.args?.firstOrNull() ?: "en")
            System.setProperty(com.star.desktop.ui.initial.NO_INTRO_VIDEO_PROPERTY, "true")
            System.setProperty(com.star.desktop.ui.sequence.edit.PROBES_PROPERTY, "true")
        }
        // Tickets #1607, #1631, #1728: on the Windows and macOS software-Skia runners a draw of a bitmap wedges _nDrawPicture (processing features too, not only @ui);
        // layout is kept, pixels are not drawn.
        val osName = System.getProperty("os.name").orEmpty()
        if (osName.startsWith("Windows") || osName.startsWith("Mac OS X")) {
            System.setProperty(com.star.desktop.ui.components.PLAIN_ART_PROPERTY, "true")
            System.setProperty(com.star.desktop.ui.components.PLAIN_PICTURES_PROPERTY, "true")
        }
        scratch = Files.createTempDirectory("star-gherkin-").toFile()
        val realHome = System.getProperty("user.home")
        System.setProperty("user.home", File(scratch, "home").apply { mkdirs() }.absolutePath)
        try {
            // Tall enough for the settings dialog's buttons to be on screen: a click lands by coordinates, and one below the window is lost.
            // A @ui feature that fails where gherkin/ui/known-gaps.json says it does passes, and says so; one that passes there fails until the
            // entry is removed (the parity backlog is that file, and it only shrinks).
            val gap = if ("@ui" in feature.tags) knownGap(feature.id) else null
            var failure: Throwable? = null
            // A feature's step (every feature, since ticket #1562) that never returns (a wait with no deadline of its own, a blocked UI thread, a waitForIdle that never goes
            // idle) would hold the job until its timeout: the watchdog dumps every thread and ends the JVM instead (ticket #415).
            watchdog = StepWatchdog(Thread.currentThread()).also { it.start() }
            runDesktopComposeUiTest(width = 1400, height = 1100, testTimeout = FEATURE_TEST_TIMEOUT) {
                try {
                    for (step in feature.steps) {
                        val method = methodMap[step.action] ?: throw RunnerError(
                            "no method for step \"$step\". Implemented steps:\n" +
                                methodMap.keys.map { "  ${it.text}" }.sorted().joinToString("\n"))
                        println("STEP: $step")
                        watchdog?.screen = runCatching {
                            val tags = onAllNodes(isRoot()).fetchSemanticsNodes().flatMap { n -> allTags(n) }.distinct().sorted()
                            "screen=${vm?.screen?.value} tags=$tags"
                        }.getOrElse { "screen unknown (${it.message})" }
                        watchdog?.enter(step.toString(), stepHangLimitMs(step.action))
                        args = step.args
                        try {
                            method(this)
                        } catch (e: Throwable) {
                            throw AssertionError("step \"$step\" failed: ${e.message}", e)
                        }
                    }
                } catch (e: Throwable) {
                    failure = e
                }
            }
            failure?.let { e ->
                if (gap == null) throw e
                println("KNOWN GAP ${feature.id} on $CLIENT: $gap\n  it failed with: ${e.message}")
                return
            }
            if (gap != null) throw RunnerError("${feature.id} passes on $CLIENT, and gherkin/ui/known-gaps.json still lists it as a gap ($gap): remove the entry")
        } finally {
            watchdog?.stop()
            saveArtifacts(feature)
            plantedMarker?.let { val _ = runCatching { it.delete() } }
            plantedMarker = null
            // A @ui feature often stops with a run going: the engine is asked to stop, so the next feature does not share it with the run.
            if ("@ui" in feature.tags) vm?.let { m -> val _ = runCatching { kotlinx.coroutines.runBlocking { kotlinx.coroutines.withTimeoutOrNull(10_000) { m.shutdown() } } } }
            scope?.cancel()
            System.setProperty("user.home", realHome)
            if ("@ui" in feature.tags) {
                com.star.desktop.i18n.Strings.setOverride(null)
                System.clearProperty(com.star.desktop.ui.initial.NO_INTRO_VIDEO_PROPERTY)
                System.clearProperty(com.star.desktop.ui.sequence.edit.PROBES_PROPERTY)
                System.clearProperty(com.star.desktop.ui.initial.CHOOSE_PATH_PROPERTY)
            }
            scratch.deleteRecursively()
        }
    }

    // ---- placeholders ----

    private fun param(name: String): String = Params.resolve(name, CLIENT, feature.id) ?: throw RunnerError("no value for {$name}")

    /** The repository root: the Gradle task passes it in; a run from an IDE falls back to walking up from the working directory. */
    private fun repoRoot(): File {
        System.getProperty("star.repo.root")?.let { return File(it) }
        var dir: File? = File("").absoluteFile
        while (dir != null) {
            if (File(dir, "gherkin/steps.json").exists()) return dir
            dir = dir.parentFile
        }
        throw RunnerError("cannot find the repo root: set -Dstar.repo.root")
    }

    /** The test-data cache, by the fetch tool's rule: the `star.test.data` property the Gradle task forwards, else `<repo>/.test-data`. */
    private fun dataCache(): File =
        System.getProperty("star.test.data")?.takeIf { it.isNotEmpty() }?.let { File(it) } ?: File(repoRoot(), ".test-data")

    /** `data:<name>` resolves to `<cache>/<name>` and must be fetched already (`test_data/fetch.sh <name>`); a plain path is left alone. */
    private fun resolveSequence(given: String): File {
        if (!given.startsWith("data:")) return File(given).let { if (it.isAbsolute) it else File(repoRoot(), given) }
        val name = given.removePrefix("data:")
        val dir = File(dataCache(), name)
        if (!File(dir, ".complete").isFile) {
            throw RunnerError("test dataset `$name` is not fetched (no ${File(dir, ".complete")}). Run: test_data/fetch.sh $name (cache: ${dataCache()}; set STAR_TEST_DATA to share one)")
        }
        return dir
    }

    // ---- steps ----

    private fun requireSettings(): Triple<Boolean, Boolean, String> = Triple(
        horizon ?: throw RunnerError("no horizon step ran before the open step"),
        moving ?: throw RunnerError("no camera step ran before the open step"),
        clean ?: throw RunnerError("no clean method step ran before the open step"),
    )

    /** A dataset directory's single video file, or the file itself. */
    private fun resolveVideo(given: String): File {
        val source = resolveSequence(given)
        if (source.isFile) return source
        val videos = source.listFiles { f -> f.isFile && f.extension.lowercase() in VIDEO_EXTS }.orEmpty()
        if (videos.size != 1) throw RunnerError("expected exactly one video in $source, found ${videos.map { it.name }}")
        return videos[0]
    }

    private fun newModel(openPath: String? = null, mode: String? = null): AppViewModel {
        // The removal pins were measured at DETECTION_STRONG (Star's own default, the cli's). A session opens at the user's remembered type, and
        // with none remembered the proto's zero value, DETECTION_MILD, so a removal feature seeds the remembered type before the view model
        // reads its preferences (user.home is the scratch home, see run()), and finishOpening only checks it. Patching the session afterwards
        // raced the daemon on a starved VM. Other features keep the client's own default.
        if (feature.steps.any { it.action in REMOVAL_ACTIONS }) {
            File(System.getProperty("user.home"), ".star.userprefs.json").writeText("""{"processingType":"strong"}""")
        }
        // A language other than English is the user's choice, as the preferences hold it: the view model applies that preference when it starts, so
        // an override set before it did is undone (the run then looked German to the test and read English). English needs no seed: it is what an
        // English system gives, and a feature about the preferences file must find it as it put it.
        feature.steps.firstOrNull { it.action == StepAction.LANGUAGE_IS }?.args?.firstOrNull()?.takeIf { it != "en" }?.let { code ->
            val file = preferencesFile()
            val preferences = runCatching { JsonParser.parseString(file.readText()).asJsonObject }.getOrElse { JsonObject() }
            preferences.addProperty("language", code)
            file.writeText(preferences.toString())
        }
        // A gallery feature can start a run (the processing modal), and this Mac must never run the GPU merge (CLAUDE.md): the scratch preferences say so,
        // whatever else they hold.
        // (a feature from the processed sequence starts runs too)
        if (feature.id == "uiRestartNow" || feature.steps.any { it.action == StepAction.SAVE_SCREENSHOT || it.action == StepAction.SAVE_WINDOW_SCREENSHOT || it.action == StepAction.PROCESSED_COPY }) {
            val file = preferencesFile()
            val preferences = runCatching { JsonParser.parseString(file.readText()).asJsonObject }.getOrElse { JsonObject() }
            preferences.addProperty("useGPUForMerge", false)
            file.writeText(preferences.toString())
        }
        val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        scope = appScope
        // No auto-open hook and no autoMode: either one suppresses the startup prompts, and the prompts are how a user sets the
        // settings this feature asks for. The sequence is opened through the view model instead, as the file chooser does.
        return AppViewModel(appScope, autoOpenPath = openPath, autoMode = mode, autoFrame = if (mode != null) 0 else null, releaseCheck = { null }).also { vm = it }
    }

    /**
     * Copies the sequence to a fresh temp dir (star derives its temp and output paths from the input directory's name, so
     * re-processing a directory in place picks up the last run's state), opens it, and answers the startup prompts.
     */
    private fun openSequence(t: ComposeUiTest) {
        requireSettings()
        val source = resolveSequence(param("sequence"))
        if (!source.isDirectory) throw RunnerError("sequence directory not found: $source")
        sequenceCopy = File(scratch, source.name)
        source.copyRecursively(sequenceCopy)
        inputFrames = sequenceCopy
        val model = newModel()
        model.openSequence(sequenceCopy.absolutePath)
        finishOpening(t, model)
    }

    /** Opens the video through the import dialog (auto-open skips it and picks TIFF16), choosing the format the feature asks for. */
    private fun importVideo(t: ComposeUiTest, inBackground: Boolean = false) {
        requireSettings()
        val source = resolveVideo(param("video"))
        sequenceCopy = File(scratch, source.name)
        source.copyTo(sequenceCopy)
        sourceVideo = sequenceCopy
        // decodeVideo writes <video dir>/<name>/image_%04d.<ext>
        inputFrames = File(scratch, sequenceCopy.nameWithoutExtension)
        val model = newModel()
        model.openVideo(sequenceCopy.absolutePath)

        // Only the dialog is composed: the start screen behind it plays an ffmpeg video background, which a test host should not spawn.
        // A never-idle Compose clock (CI: the AWT thread spun in Skia drawPicture, #1563) would hold setContent forever, so its frames are
        // stepped by hand with autoAdvance off, and the waitFor below bounds the dialog appearing.
        t.mainClock.autoAdvance = false
        try {
            t.setContent { VideoImportDialog(sequenceCopy.absolutePath, probe = { null }, onImport = model::confirmVideoImport, onCancel = model::cancelVideoImport, freeSpacePollMs = FREE_SPACE_READ_ONCE) }
            repeat(5) { t.mainClock.advanceTimeByFrame() }
        } finally {
            t.mainClock.autoAdvance = true
        }
        val format = FrameFormatChoice.valueOf(param("frame_format").uppercase())
        waitFor(t, "the video import dialog", UI_TIMEOUT_MS) { t.onAllNodesWithTagExists("videoimport.import") }
        t.onNodeWithTag("videoimport.format.${format.name.lowercase()}").performClick()
        // The box starts off for H.264 (the probe is not run here, so for every video): once, to go to the main screen while the frames
        // are still being extracted, and the run then waits for them as it goes.
        if (inBackground) t.onNodeWithTag("videoimport.background").performClick()
        t.onNodeWithTag("videoimport.import").performClick()
        finishOpening(t, model)
    }

    /** Why [feature] is a known gap of this client, from gherkin/ui/known-gaps.json; null when it is not one. */
    private fun knownGap(feature: String): String? {
        val file = File(repoRoot(), "gherkin/ui/known-gaps.json").takeIf { it.isFile } ?: return null
        val gaps = JsonParser.parseString(file.readText()).asJsonObject.getAsJsonObject("gaps") ?: return null
        return gaps.getAsJsonObject(feature)?.get(CLIENT)?.asString
    }

    /**
     * The focus target that stands in for the real window's key handler. The app hears keys through `Window(onKeyEvent)` (Main.kt), which gets
     * them whatever holds focus, or nothing; this focusable Box gets them only while focus is inside it. So when a focused node goes away (a
     * sheet's `defaultAction` scrim, when the sheet closes) and leaves nothing focused, [pressKey] gives the focus back to it first.
     */
    private val hostFocus = androidx.compose.ui.focus.FocusRequester()

    @androidx.compose.runtime.Composable
    private fun KeyHost(model: AppViewModel, content: @androidx.compose.runtime.Composable () -> Unit) {
        val focus = hostFocus
        androidx.compose.foundation.layout.Box(
            androidx.compose.ui.Modifier.focusRequester(focus).focusable().onKeyEvent { com.star.desktop.ui.app.handleGlobalKey(it, model) },
        ) { content() }
        androidx.compose.runtime.LaunchedEffect(Unit) { focus.requestFocus() }
    }

    // ---- the @ui steps ----

    /** A fresh copy of the sequence, as [openSequence] makes one: star derives its temp and output paths from the input directory's name. */
    private fun copySequenceStep(t: ComposeUiTest) {
        val source = resolveSequence(param("sequence"))
        if (!source.isDirectory) throw RunnerError("sequence directory not found: $source")
        sequenceCopy = File(scratch, source.name)
        source.copyRecursively(sequenceCopy)
        inputFrames = sequenceCopy
    }

    /** Opens the copy as the file chooser does, and stops there: the startup questions are the feature's to answer. */
    private fun openCopiedSequence(t: ComposeUiTest, askingTheStartupQuestions: Boolean = true) {
        if (!::sequenceCopy.isInitialized) throw RunnerError("\"a fresh copy of the sequence\" has not run")
        // The view model's own dev hook lands in the edit screen without the startup questions, as the gui's launch argument does.
        val model = if (askingTheStartupQuestions) newModel().also { it.openSequence(sequenceCopy.absolutePath) }
                    else newModel(openPath = sequenceCopy.absolutePath, mode = "edit")
        finishOpening(t, model, answer = false)
    }

    /**
     * A grid cell is lazy: in the one-column grid of the test window only the cells near the scroll position are composed, so a cell a few
     * rows away is not in the tree to click. Scrolls the grid to it, as a user would (the mac gui runner's `scrollGridToBuild`).
     */
    private fun scrollGridToCell(t: ComposeUiTest, id: String) {
        val index = id.removePrefix("grid.cell.").takeIf { id.startsWith("grid.cell.") }?.toIntOrNull() ?: return
        if (t.onAllNodesWithTagExists(id)) return
        val grid = t.onAllNodes(hasScrollToIndexAction())
        if (grid.fetchSemanticsNodes().isEmpty()) return
        grid[0].performScrollToIndex(index)
        t.waitForIdle()
    }

    /** Clicks the control; where a list has one per row (the recents' remove button), the first, which is the row on top. */
    private fun clickId(t: ComposeUiTest, id: String) {
        scrollGridToCell(t, id)
        waitFor(t, "\"$id\"", UI_TIMEOUT_MS) { t.onAllNodesWithTagExists(id) }
        t.waitForIdle()
        val node = t.onAllNodes(hasTestTag(id))[0]
        val config = node.fetchSemanticsNode().config
        // A button or a switch is pressed through its own action: a pointer click on the ones in the right panel (under a hover tip) did not
        // reach them in the test host. A field, or a spot on the frame that has no action, needs the pointer, which is what a user's click is.
        val role = config.getOrNull(SemanticsProperties.Role)
        if ((role == Role.Button || role == Role.Switch) && SemanticsActions.OnClick in config && SemanticsProperties.Disabled !in config) {
            node.performSemanticsAction(SemanticsActions.OnClick)
        } else {
            waitUntilUncovered(t, id)
            // A spot on the frame has no action, only a place, and the place moves as the controls under the frame view change height.
            if (SemanticsActions.OnClick !in config) {
                waitUntilLoaded(t)
                t.pointerInPlace(id) { listOf(center) }
            } else {
                t.onAllNodes(hasTestTag(id))[0].performClick()
            }
        }
    }

    /**
     * Before the pointer is put on a control: waits for any dialog over it to leave the screen. A click that closed one returns before the
     * dialog is gone, and a pointer click sent then lands on its scrim and is lost. (Not for [clickId]'s buttons, pressed through their
     * own action, which no scrim is in the way of.)
     */
    private fun waitUntilUncovered(t: ComposeUiTest, id: String) {
        waitFor(t, "the dialog over \"$id\" to close", UI_TIMEOUT_MS) { !t.coveredByScrim(id) }
        t.waitForIdle()
    }

    /** Waits for the current frame's outlier views: until they are in, a click on a group may find nothing there. */
    private fun waitUntilLoaded(t: ComposeUiTest) {
        val loading = listOf("ui.loading_outlier_views", "ui.loading_outlier_trash_views").map { com.star.desktop.i18n.localized(it) }
        waitFor(t, "the outlier views to load", UI_TIMEOUT_MS) { loading.all { t.onAllNodesWithText(it).fetchSemanticsNodes().isEmpty() } }
        t.waitForIdle()
    }

    /** A click with the command (control off a Mac) key held, or a right click: by the pointer, which is what a cell reads them from. */
    private fun clickWith(t: ComposeUiTest, id: String, command: Boolean = false, shift: Boolean = false, right: Boolean = false) {
        scrollGridToCell(t, id)
        waitFor(t, "\"$id\"", UI_TIMEOUT_MS) { t.onAllNodesWithTagExists(id) }
        t.waitForIdle()
        waitUntilUncovered(t, id)
        val mac = System.getProperty("os.name").orEmpty().startsWith("Mac", ignoreCase = true)
        val modifier = if (shift) Key.ShiftLeft else if (mac) Key.MetaLeft else Key.CtrlLeft
        waitUntilLoaded(t)
        // the key is held through the key scope (the mouse one has none), and the pointer events carry it
        if (command || shift) t.onRoot().performKeyInput { keyDown(modifier) }
        try {
            t.pointerInPlace(id, if (right) MouseButton.Secondary else MouseButton.Primary) { listOf(center) }
        } finally {
            if (command || shift) t.onRoot().performKeyInput { keyUp(modifier) }
        }
        t.waitForIdle()
    }

    /**
     * Waits for the run that has begun to end: the progress line says "<complete>/<total>/idle" with every frame complete, once it has said
     * "running" (a run that has not begun reads the same, so the feature first sees the processing screen come up). The line is in the left panel
     * of the edit and scrub screens, so the feature looks away from the processing screen (Preview) and to one of them first.
     */
    private fun waitForProcessingToFinish(t: ComposeUiTest) {
        var sawRunning = false
        var last = "(none)"
        val stall = ProgressStall(STALL_LIMIT_MS * 1_000_000)
        val model = vm
        waitFor(t, "processing to finish", 20L * 60_000, {
            "(last progress: $last, runsStarted ${model?.openRunsStarted}, isProcessing ${model?.openIsProcessing})"
        }) {
            val state = semanticsOf(t, "processing.progress")?.getOrNull(SemanticsProperties.StateDescription)
            stall.observe(state)
            if (state == null) return@waitFor false
            last = state
            val parts = state.split('/')
            if (parts.size != 3) return@waitFor false
            if (parts[2] == "running") sawRunning = true
            // a run that began and ended between two polls was never read as "running": the view model knows it started and is over
            if (model != null && model.openRunsStarted > 0 && !model.openIsProcessing) sawRunning = true
            sawRunning && parts[2] == "idle" && (parts[1].toIntOrNull() ?: 0) > 0 && parts[0] == parts[1]
        }
    }

    /**
     * Waits for [id] to come up while the run goes on: for the post-render prompt, which covers the progress line the moment the run ends, so the
     * end cannot be read from it. The wait is bounded by progress as the wait for processing to finish is: the progress line, with the processing
     * modal's overall and headline text, is watched for change, and a run whose every one of them sits still for the stall limit fails.
     */
    private fun expectShownAtEndOfProcessing(t: ComposeUiTest, id: String) {
        val model = vm ?: throw RunnerError("nothing has been opened")
        var last = "(none)"
        val stall = ProgressStall(STALL_LIMIT_MS * 1_000_000)
        waitFor(t, "\"$id\" at the end of processing", 20L * 60_000, { "(last progress: $last)" }) {
            if (t.onAllNodes(hasTestTag(id), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()) return@waitFor true
            model.error.value?.let { throw RunnerError("the app reported an error while processing: $it") }
            model.engineDown.value?.let { throw RunnerError("the engine stopped while processing: $it") }
            val progress = semanticsOf(t, "processing.progress")?.getOrNull(SemanticsProperties.StateDescription)
            val overall = semanticsOf(t, "processing.overall")?.getOrNull(SemanticsProperties.Text)?.joinToString { it.text }
            val headline = semanticsOf(t, "processing.headline")?.getOrNull(SemanticsProperties.Text)?.joinToString { it.text }
            last = "progress $progress, overall $overall, headline $headline"
            stall.observe(last)
            false
        }
    }

    /**
     * Waits for the run to be idle, whether or not every frame is complete (a run that another start put an end to leaves the frames it
     * cleared unfinished). It has to stay idle for three seconds, so the moment between a run being stopped and the next one starting is
     * not taken for the end.
     */
    private fun waitForProcessingToStop(t: ComposeUiTest) {
        var idleSince: Long? = null
        var last = "(none)"
        waitFor(t, "processing to stop", 20L * 60_000, { "(last progress: $last)" }) {
            val state = semanticsOf(t, "processing.progress")?.getOrNull(SemanticsProperties.StateDescription)
            val idle = state != null && state.split('/').let { it.size == 3 && it[2] == "idle" }
            if (state != null) last = state
            if (!idle) { idleSince = null; return@waitFor false }
            val since = idleSince ?: System.nanoTime().also { idleSince = it }
            System.nanoTime() - since >= IDLE_STOPPED_NS
        }
    }

    /**
     * Drags a small box around the element: from a point up and to the left of its centre to one down and to the right, the pointer moving in
     * steps (a drag has to cross the touch slop to be one). The events go to whatever is under the pointer, which is the frame's canvas for a
     * group's probe.
     */
    private fun dragAround(t: ComposeUiTest, id: String) {
        waitFor(t, "\"$id\"", UI_TIMEOUT_MS) { t.onAllNodesWithTagExists(id) }
        t.waitForIdle()
        waitUntilUncovered(t, id)
        waitUntilLoaded(t)
        t.pointerInPlace(id) {
            val from = center - Offset(DRAG_HALF_PX, DRAG_HALF_PX)
            val step = Offset(2 * DRAG_HALF_PX / DRAG_STEPS, 2 * DRAG_HALF_PX / DRAG_STEPS)
            List(DRAG_STEPS + 1) { from + step * it.toFloat() }
        }
    }

    /**
     * Clicks the control that shows the catalogue's text for [key]: of those that can be clicked, the last in the tree, which is the one in a
     * dialog when one is up. For the choices of a picker that carries no identifier of its own.
     */
    private fun clickLabel(t: ComposeUiTest, key: String) {
        val text = com.star.desktop.i18n.localized(key)
        val clickable = hasText(text) and hasClickAction() and isEnabled()
        waitFor(t, "a control labelled \"$text\"", 20_000) { t.onAllNodes(clickable).fetchSemanticsNodes().isNotEmpty() }
        t.waitForIdle()
        val all = t.onAllNodes(clickable)
        all[all.fetchSemanticsNodes().size - 1].performSemanticsAction(SemanticsActions.OnClick)
    }

    /** Lets [seconds] pass with the app running: for what shows only after a timer in the daemon has gone off, which no condition can wait for. */
    private fun waitSeconds(t: ComposeUiTest, seconds: Int) {
        val end = System.nanoTime() + seconds * 1_000_000_000L
        waitFor(t, "$seconds seconds to pass", seconds * 1000L + 10_000) { System.nanoTime() >= end }
    }

    private fun expectShown(t: ComposeUiTest, id: String, shown: Boolean) {
        // The unmerged tree: a control inside a merging parent (the badge on a grid cell, whose text the cell's own node takes in) is drawn, and so
        // shown, though only the unmerged tree has it under its own tag; "is not shown" of it would otherwise pass whether it was drawn or not.
        val model = vm
        val detail = { if (id == "processing.modal") "(showProcessingModal ${model?.openShowsProcessingModal}, isProcessing ${model?.openIsProcessing})" else "" }
        waitFor(t, "\"$id\" ${if (shown) "shown" else "not shown"}", UI_TIMEOUT_MS, detail) {
            t.onAllNodes(hasTestTag(id), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() == shown
        }
    }

    /** The control's semantics: from the merged tree, else (a text under a merging parent) from the unmerged one. */
    private fun semanticsOf(t: ComposeUiTest, id: String) =
        (t.onAllNodes(hasTestTag(id)).fetchSemanticsNodes().firstOrNull() ?: t.onAllNodes(hasTestTag(id), useUnmergedTree = true).fetchSemanticsNodes().firstOrNull())?.config

    /** The element is higher in the window than [other]: its top edge is above the other's (y grows down), for the order of a list. */
    private fun expectAbove(t: ComposeUiTest, id: String, other: String) {
        expectShown(t, id, shown = true)
        expectShown(t, other, shown = true)
        fun top(tag: String) = t.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().firstOrNull()?.boundsInRoot?.top
        waitFor(t, "\"$id\" above \"$other\"", 20_000, { "(tops ${top(id)} and ${top(other)})" }) {
            val a = top(id)
            val b = top(other)
            a != null && b != null && a < b
        }
    }

    private fun expectSelected(t: ComposeUiTest, id: String, selected: Boolean) {
        expectShown(t, id, shown = true)
        waitFor(t, "\"$id\" ${if (selected) "selected" else "not selected"}", 20_000, { "(Selected: ${semanticsOf(t, id)?.getOrNull(SemanticsProperties.Selected)})" }) {
            (semanticsOf(t, id)?.getOrNull(SemanticsProperties.Selected) ?: false) == selected
        }
    }

    private fun expectOn(t: ComposeUiTest, id: String, on: Boolean) {
        expectShown(t, id, shown = true)
        waitFor(t, "\"$id\" ${if (on) "on" else "off"}", 20_000, { "(ToggleableState: ${semanticsOf(t, id)?.getOrNull(SemanticsProperties.ToggleableState)})" }) {
            (semanticsOf(t, id)?.getOrNull(SemanticsProperties.ToggleableState) == ToggleableState.On) == on
        }
    }

    /** Clicks the field and replaces what it holds with [text], leaving it focused, as a user does before pressing Return. */
    private fun typeInto(t: ComposeUiTest, text: String, id: String) {
        clickId(t, id)
        t.onAllNodes(hasTestTag(id))[0].performTextReplacement(text)
    }

    /** The control has the keyboard (a text field being typed into), or not. */
    private fun expectFocus(t: ComposeUiTest, id: String, focused: Boolean) {
        expectShown(t, id, shown = true)
        waitFor(t, "\"$id\" ${if (focused) "to have" else "not to have"} the keyboard", 20_000, { "(Focused: ${semanticsOf(t, id)?.getOrNull(SemanticsProperties.Focused)})" }) {
            (semanticsOf(t, id)?.getOrNull(SemanticsProperties.Focused) ?: false) == focused
        }
    }

    /** The control takes clicks (a button that is not greyed out), or does not. */
    private fun expectEnabled(t: ComposeUiTest, id: String, enabled: Boolean) {
        expectShown(t, id, shown = true)
        waitFor(t, "\"$id\" ${if (enabled) "enabled" else "disabled"}", 20_000, { "(Disabled: ${semanticsOf(t, id)?.contains(SemanticsProperties.Disabled)})" }) {
            val config = semanticsOf(t, id)
            config != null && !config.contains(SemanticsProperties.Disabled) == enabled
        }
    }

    /** The folder the processed copy's videos are written to: its config's `outputPath`. */
    private fun processedOutputFolder(): File {
        val config = processedConfig ?: throw RunnerError("\"a processed copy of the sequence\" has not run")
        val path = JsonParser.parseString(config.readText()).asJsonObject["outputPath"]?.asString ?: throw RunnerError("${config.path} has no outputPath")
        return File(path)
    }

    /**
     * The processed copy's video settings become VP9 in Matroska, which the Render Video dialog starts from (L12). A ten-frame ProRes render is
     * done in a few seconds, and a Windows runner needs about that long to get from Render to Cancel; VP9 at this size takes far longer.
     */
    private fun slowEncoder() {
        val config = processedConfig ?: throw RunnerError("\"a processed copy of the sequence\" has not run")
        val json = JsonParser.parseString(config.readText()).asJsonObject
        json.addProperty("codec", "vp9")
        json.addProperty("encoder", "libvpx-vp9")
        json.addProperty("pixelFormat", "yuv420p")
        json.addProperty("muxer", "matroska")
        config.writeText(Gson().toJson(json))
    }

    /**
     * The processed copy's run takes one frame at a time: the Custom profile with a pipeline depth of 1 and a CPU gate width of 1 (`Config.resources`
     * reads both only under Custom). A run over the 19-frame sequence is then about 19 serial frames, each with one native (OpenCV) operation at a time,
     * which outlasts the UI steps between two starts on a slow runner and leaves the other cores to the UI, so those steps are quicker too.
     */
    private fun slowFrames() {
        val config = processedConfig ?: throw RunnerError("\"a processed copy of the sequence\" has not run")
        val json = JsonParser.parseString(config.readText()).asJsonObject
        json.addProperty("resourceProfile", "custom")
        json.addProperty("numberOfFramesToProcessConcurrently", 1)
        // CustomResourceLimits has six required keys, so keep the object's others and change only the width (Full's values if it is absent)
        val limits = json["customResources"]?.takeIf { it.isJsonObject }?.asJsonObject ?: JsonObject().also {
            it.addProperty("qos", "userInitiated")
            it.addProperty("gpuWidth", 8)
            it.addProperty("gpuDutyCycle", 1.0)
            it.addProperty("diskStreamsPerVolume", 4)
            it.addProperty("ioPolicy", "default")
        }
        limits.addProperty("cpuWidth", 1)
        json.add("customResources", limits)
        config.writeText(Gson().toJson(json))
    }

    /**
     * Frame [to] of the processed copy gets frame [from]'s outlier groups: its folder `<config folder>/outliers/<n>` (the config's `tempOutputPath` is the
     * config's folder) is replaced by a copy of [from]'s, so the two frames hold groups at the same pixels, which is what the multi-choice sheet matches
     * on. The cli's static-sky frames share no group positions. Throws when [from] has no groups, so the feature cannot pass without any. Runs before the
     * copy is opened: frames read these files when they load.
     */
    private fun plantGroups(to: Int, from: Int) {
        val config = processedConfig ?: throw RunnerError("\"a processed copy of the sequence\" has not run")
        if (to == from || to < 0 || from < 0) throw RunnerError("plantGroups needs two different frames, got $to and $from")
        val outliers = File(config.parentFile, "outliers")
        val source = File(outliers, "$from")
        val target = File(outliers, "$to")
        val bin = File(source, "outliers.bin")
        if (!bin.isFile || bin.length() < 2) throw RunnerError("frame $from has no $bin")
        val head = bin.inputStream().use { it.readNBytes(2) }
        if ((head[0].toInt() and 0xff) or ((head[1].toInt() and 0xff) shl 8) == 0) throw RunnerError("frame $from has no outlier groups to plant")
        if (target.exists() && !target.deleteRecursively()) throw RunnerError("could not remove $target")
        source.copyRecursively(target)
    }

    /** The file in the processed copy's working folder that holds the merge of every frame but the first (StarCore's `MergeOp.heldFromFrame`). */
    private var runHold: File? = null

    /**
     * The processed copy's run is held after its first frame: `merge.hold` (text `1`) in the folder of its config.json, which is the config's
     * `tempOutputPath`, so the engine parks the merge of every frame from index 1 on until [releaseRun]. The run then cannot end however slow the
     * UI steps are; frame 0 merges, the others wait.
     */
    private fun holdRun() {
        val config = processedConfig ?: throw RunnerError("\"a processed copy of the sequence\" has not run")
        runHold = File(config.parentFile, "merge.hold").also { it.writeText("1") }
    }

    /** Lets the held run go on: removes the file that held it. */
    private fun releaseRun(t: ComposeUiTest) {
        val hold = runHold ?: throw RunnerError("\"the processed copy's run is held after its first frame\" has not run")
        if (hold.exists() && !hold.delete()) throw RunnerError("could not remove $hold")
        t.waitForIdle()
    }

    /** The videos in [folder] (not its subfolders), by the containers a render writes. */
    private fun videosIn(folder: File): List<File> =
        folder.listFiles().orEmpty().filter { it.isFile && it.extension.lowercase() in setOf("mov", "mp4", "mkv", "avi") }

    /**
     * The one video the render wrote has a frame for each image of the processed copy's sequence, at [framesPerSecond]. Read with the bundled
     * ffprobe (the @ui shard builds no star-output-verify).
     */
    private fun renderedVideoHasEveryFrame(t: ComposeUiTest, framesPerSecond: Int) {
        val config = processedConfig ?: throw RunnerError("\"a processed copy of the sequence\" has not run")
        val folder = processedOutputFolder()
        waitFor(t, "a video in ${folder.path}", 60_000) { videosIn(folder).isNotEmpty() }
        val found = videosIn(folder)
        if (found.size != 1) throw RunnerError("expected one rendered video in ${folder.path}, found ${found.map { it.name }}")
        // the frames: the sequence's images, beside its working folder (`input/<name>` for `input/star_temp_<name>`)
        val working = config.parentFile
        val sequence = File(working.parentFile, working.name.removePrefix("star_temp_"))
        val images = sequence.listFiles().orEmpty().filter { it.extension.lowercase() in setOf("tif", "tiff", "jpg", "jpeg", "png") }
        if (images.isEmpty()) throw RunnerError("no images in ${sequence.path}")
        val bin = File(repoRoot(), "external_binaries/bin")
        val ffprobe = listOf("ffprobe", "ffprobe.exe").map { File(bin, it) }.firstOrNull { it.canExecute() } ?: File("ffprobe")
        val process = ProcessBuilder(
            ffprobe.path, "-v", "error", "-count_frames", "-select_streams", "v:0", "-show_entries", "stream=nb_read_frames,r_frame_rate",
            "-of", "default=noprint_wrappers=1", found[0].path,
        ).redirectErrorStream(true).start()
        val text = process.inputStream.bufferedReader().readText()
        if (process.waitFor() != 0) throw RunnerError("ffprobe failed on ${found[0].path}:\n$text")
        fun value(key: String) = text.lines().firstOrNull { it.startsWith("$key=") }?.removePrefix("$key=")?.trim()
        val frames = value("nb_read_frames")?.toIntOrNull()
        val rate = value("r_frame_rate")
        if (frames == null || rate == null) throw RunnerError("ffprobe's answer has no frame count and rate:\n$text")
        if (frames != images.size) throw RunnerError("${found[0].name} has $frames frames, the sequence ${images.size}")
        if (rate != "$framesPerSecond/1") throw RunnerError("${found[0].name} is at $rate, expected $framesPerSecond/1")
    }

    /** No video is in the output folder, now or soon (a cancelled render's partial file goes when its process has ended). */
    private fun noVideoLeft(t: ComposeUiTest) {
        val folder = processedOutputFolder()
        waitFor(t, "the output folder to hold no video", 30_000, { "(${videosIn(folder).map { it.name }})" }) { videosIn(folder).isEmpty() }
    }

    /** The first whole number in the control's text is [number]: what an open field holds, or the text of a control that shows it. */
    private fun expectHolds(t: ComposeUiTest, id: String, number: Int) {
        expectShown(t, id, shown = true)
        fun texts(): List<String> = semanticsOf(t, id)?.let { c ->
            listOfNotNull(c.getOrNull(SemanticsProperties.EditableText)?.text) + c.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text }
        }.orEmpty()
        waitFor(t, "\"$id\" to hold $number", 20_000, { "(it says ${texts()})" }) { texts().any { Regex("[0-9]+").find(it)?.value?.toIntOrNull() == number } }
    }

    /** The control's text is exactly [expected]. */
    private fun expectSays(t: ComposeUiTest, id: String, expected: String) {
        expectShown(t, id, shown = true)
        fun texts() = semanticsOf(t, id)?.getOrNull(SemanticsProperties.Text)?.map { it.text }.orEmpty()
        fun others() = listOf("status.keep", "status.remove", "status.state").filter { it != id }
            .joinToString(", ") { o -> "$o=${semanticsOf(t, o)?.getOrNull(SemanticsProperties.Text)?.map { it.text }.orEmpty()}" }
        waitFor(t, "\"$id\" to say \"$expected\"", UI_TIMEOUT_MS, { "(it says ${texts()}; $id's neighbours: ${others()})" }) { expected in texts() || texts().joinToString("") == expected }
    }

    /** The control says [expected] now, with no waiting for it to: for a state that must have been there all along. */
    private fun expectStillSays(t: ComposeUiTest, id: String, expected: String) {
        t.waitForIdle()
        val texts = semanticsOf(t, id)?.getOrNull(SemanticsProperties.Text)?.map { it.text }.orEmpty()
        if (expected !in texts && texts.joinToString("") != expected) throw RunnerError("\"$id\" does not say \"$expected\" (it says $texts)")
    }

    /** The control says something other than [unwanted] before long: for a count that is to move from a value it is known to start on. */
    private fun expectStopsSaying(t: ComposeUiTest, id: String, unwanted: String) {
        expectShown(t, id, shown = true)
        fun texts() = semanticsOf(t, id)?.getOrNull(SemanticsProperties.Text)?.map { it.text }.orEmpty()
        waitFor(t, "\"$id\" to stop saying \"$unwanted\"", UI_TIMEOUT_MS, { "(it says ${texts()})" }) { unwanted !in texts() && texts().joinToString("") != unwanted }
    }

    private var notedSays: String? = null

    /** Remembers what the control says now, for [expectSaysOneFewer]. */
    private fun noteSays(t: ComposeUiTest, id: String) {
        expectShown(t, id, shown = true)
        t.waitForIdle()
        notedSays = semanticsOf(t, id)?.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text } ?: throw RunnerError("\"$id\" says nothing to note")
    }

    /** The control says what [noteSays] noted with its leading whole number one lower: a count that one click took one off. */
    private fun expectSaysOneFewer(t: ComposeUiTest, id: String) {
        val noted = notedSays ?: throw RunnerError("nothing noted: \"I note what \"$id\" says\" has to come first")
        val m = Regex("^([0-9]+)(.*)$", RegexOption.DOT_MATCHES_ALL).find(noted) ?: throw RunnerError("the noted text \"$noted\" does not start with a number")
        val expected = "${m.groupValues[1].toInt() - 1}${m.groupValues[2]}"
        expectSays(t, id, expected)
    }

    /** The control says something with [part] in it before long: for a line whose rest the feature does not pin (the steps a run is working on). */
    private fun expectSaysSomethingWith(t: ComposeUiTest, id: String, part: String) {
        expectShown(t, id, shown = true)
        fun texts() = semanticsOf(t, id)?.getOrNull(SemanticsProperties.Text)?.map { it.text }.orEmpty()
        waitFor(t, "\"$id\" to say something with \"$part\"", UI_TIMEOUT_MS, { "(it says ${texts()})" }) { texts().any { part in it } }
    }

    /** The control's text is the catalogue's English text for [key]. */
    private fun expectReads(t: ComposeUiTest, id: String, key: String) {
        expectShown(t, id, shown = true)
        val expected = com.star.desktop.i18n.localized(key)
        fun texts() = semanticsOf(t, id)?.getOrNull(SemanticsProperties.Text)?.map { it.text }.orEmpty()
        waitFor(t, "\"$id\" to read \"$expected\"", 20_000, { "(it reads ${texts()})" }) { expected in texts() || texts().joinToString("") == expected }
    }

    /** `return`, `escape`, `tab`, `space`, an arrow, or one character, with modifiers before it: `cmd+w`, `shift+cmd+,`. */
    private fun pressKey(t: ComposeUiTest, spec: String) {
        val parts = spec.lowercase().split('+')
        val name = parts.last().ifEmpty { throw RunnerError("\"$spec\" is not a key") }
        val mac = System.getProperty("os.name").orEmpty().startsWith("Mac", ignoreCase = true)
        val modifiers = parts.dropLast(1).map {
            when (it) {
                "cmd", "command" -> if (mac) Key.MetaLeft else Key.CtrlLeft
                "shift" -> Key.ShiftLeft
                "alt", "option" -> Key.AltLeft
                "ctrl", "control" -> Key.CtrlLeft
                else -> throw RunnerError("\"$it\" is not a modifier (in \"$spec\")")
            }
        }
        val key = when (name) {
            "return", "enter" -> Key.Enter
            "escape", "esc" -> Key.Escape
            "tab" -> Key.Tab
            "space" -> Key.Spacebar
            "left" -> Key.DirectionLeft
            "right" -> Key.DirectionRight
            "up" -> Key.DirectionUp
            "down" -> Key.DirectionDown
            else -> {
                if (name.length != 1) throw RunnerError("\"$name\" is not a key I know (in \"$spec\")")
                Key(java.awt.event.KeyEvent.getExtendedKeyCodeForChar(name[0].code))
            }
        }
        t.waitForIdle()
        // A hover tip that is up (a click on a field with one shows it) is a second root, and keys must go to the window's: the pointer is moved
        // off the tip's control, which closes it.
        if (t.onAllNodes(isRoot()).fetchSemanticsNodes().size > 1) {
            t.onAllNodes(isRoot())[0].performMouseInput { moveTo(Offset(1f, 1f)) }
            val _ = runCatching { waitFor(t, "a hover tip to close", 5_000) { t.onAllNodes(isRoot()).fetchSemanticsNodes().size == 1 } }
        }
        // A real window hands a key that is a menu item's accelerator to the menu bar; this host has none, so the command is run here instead and
        // the key does not also go to Compose (a press acts once).
        val pressed = vm?.let { model ->
            val has = { k: Key -> k in modifiers }
            val menus = t.runOnUiThread { starMenusNow(model) }
            menuCommandFor(menus, key, has(Key.CtrlLeft), has(Key.MetaLeft), has(Key.AltLeft), has(Key.ShiftLeft))
        }
        if (pressed != null) {
            t.runOnUiThread { pressed.onClick() }
            t.waitForIdle()
            return
        }
        // The real window hears a key with nothing focused (Window(onKeyEvent)); this host hears it only through its focusable Box. When nothing
        // holds focus (the node that had it went away, as a closed sheet's scrim does), the host takes it back so the key is not dropped. A
        // focused text field or an open dialog's scrim keeps the keyboard.
        if (t.onAllNodes(isFocused()).fetchSemanticsNodes().isEmpty()) {
            t.runOnUiThread { runCatching { hostFocus.requestFocus() } }   // throws only if no KeyHost is composed yet
            t.waitForIdle()
        }
        t.onAllNodes(isRoot())[0].performKeyInput {
            modifiers.forEach { keyDown(it) }
            keyDown(key); keyUp(key)
            modifiers.asReversed().forEach { keyUp(it) }
        }
    }

    private fun finishOpening(t: ComposeUiTest, model: AppViewModel, answer: Boolean = true) {
        // The sequence opens in the background, driven by the view model and not by composition. Nothing is composed until it has:
        // the start screen (the first thing StarApp would draw) plays an ffmpeg video background, which a test host should not spawn, so
        // it is not composed. (A @ui feature turns the video off, so one that wants the start screen can have it.)
        val deadline = System.nanoTime() + OPEN_TIMEOUT_MS * 1_000_000
        while (model.screen.value !is AppScreen.Sequence) {
            model.error.value?.let { throw RunnerError("the app reported an error while opening: $it") }
            if (System.nanoTime() > deadline) throw RunnerError(
                "timed out after ${OPEN_TIMEOUT_MS / 1000}s waiting for the sequence to open (screen: ${model.screen.value})\n" + processSnapshot())
            Thread.sleep(50)
        }
        if (feature.steps.any { it.action in REMOVAL_ACTIONS }) {
            val detection = model.sessions.session.value?.config?.detectionType
            if (detection != com.star.proto.DetectionType.DETECTION_STRONG) throw RunnerError("the session opened at detection type $detection, not DETECTION_STRONG")
        }
        showApp(t, model)
        if (answer) answerStartupPrompts(t, model)
    }

    /**
     * Composes the app. What `Main.kt` hangs on the window and not in [StarApp], a @ui feature hosts the same way: the window's key handler
     * (`Window(onKeyEvent = ...)`) on an ancestor, in the bubble phase, with the focus put on it to begin with.
     */
    private fun showApp(t: ComposeUiTest, model: AppViewModel) {
        // The dialogs' free-space poll would keep this clock from ever idling (the AWT thread renders frame after frame, waitFor never returns,
        // the watchdog reads it as a Skia wedge, #1741): read once, as importVideo does.
        if ("@ui" in feature.tags) t.setContent {
            androidx.compose.runtime.CompositionLocalProvider(
                com.star.desktop.ui.components.LocalReduceMotion provides true,
                com.star.desktop.ui.dialogs.LocalFreeSpacePollMs provides FREE_SPACE_READ_ONCE,
            ) {
                KeyHost(model) { SecondaryWindowOverlay(model) { StarApp(model) } }
            }
        } else t.setContent {
            androidx.compose.runtime.CompositionLocalProvider(com.star.desktop.ui.dialogs.LocalFreeSpacePollMs provides FREE_SPACE_READ_ONCE) { StarApp(model) }
        }
    }

    /** True for a feature with a step that reads the outlier window's title: its content is then composed while the window is open. */
    private var readsWindowTitles = false

    /** The secondary window the parity gallery is drawing now (null the rest of the time). */
    private val shownWindow = androidx.compose.runtime.mutableStateOf<SecondaryWindow?>(null)

    /**
     * The test host has no AWT window to show a secondary window in, so for a screenshot of one its content (`SecondaryWindowContent`, which `Main.kt`
     * puts in its `Window` too) is drawn over the app at the size the window opens at, tagged so the capture is of that and not of the app behind it.
     */
    @androidx.compose.runtime.Composable
    private fun SecondaryWindowOverlay(model: AppViewModel, app: @androidx.compose.runtime.Composable () -> Unit) {
        androidx.compose.foundation.layout.Box {
            app()
            val kind = shownWindow.value
            // A feature that reads the outlier window's rows or title (`the "outlier" window is titled`) has its content composed while the
            // window is open, as `Main.kt`'s AWT window would show it; the test host cannot see that window. Laid out at the window's size but
            // reported 0 by 0, so it takes no room from the app and no pointer input goes to it. Other features are left as they were.
            if (kind == null && readsWindowTitles) {
                val open by model.showOutlierWindow.collectAsState()
                val screen by model.screen.collectAsState()
                val svm = (screen as? AppScreen.Sequence)?.vm
                if (open && svm != null) {
                    androidx.compose.foundation.layout.Box(
                        androidx.compose.ui.Modifier.layout { measurable, _ ->
                            val win = SecondaryWindow.OUTLIER.size
                            val placeable = measurable.measure(androidx.compose.ui.unit.Constraints.fixed(win.width.roundToPx(), win.height.roundToPx()))
                            layout(0, 0) { placeable.place(0, 0) }
                        },
                    ) { SecondaryWindowContent(SecondaryWindow.OUTLIER, model, svm) }
                }
            }
            if (kind != null) {
                val screen by model.screen.collectAsState()
                androidx.compose.foundation.layout.Box(
                    androidx.compose.ui.Modifier
                        .size(kind.size.width, kind.size.height)
                        .background(com.star.desktop.ui.theme.StarColors.appBackground)
                        .testTag(WINDOW_SHOT_TAG),
                ) { SecondaryWindowContent(kind, model, (screen as? AppScreen.Sequence)?.vm) }
            }
        }
    }

    /** Horizon → camera → (select horizon: No) → what to remove → Start processing, as a user answers them. */
    private fun answerStartupPrompts(t: ComposeUiTest, model: AppViewModel) {
        val (hasHorizon, isMoving, cleanMethod) = requireSettings()
        fun click(tag: String) {
            waitFor(t, "the startup prompt `$tag`", UI_TIMEOUT_MS) {
                model.error.value?.let { throw RunnerError("the app reported an error during the startup prompts: $it") }
                t.onAllNodesWithTagExists(tag)
            }
            // A click that lands before the card has been laid out is lost, and on a busy machine that happens: each answer replaces
            // the prompt, so a prompt that is still there a few seconds later was not answered. Click again.
            repeat(5) { attempt ->
                t.onNodeWithTag(tag).performClick()
                val gone = System.nanoTime() + 8_000_000_000L
                while (t.onAllNodesWithTagExists(tag) && System.nanoTime() < gone) { t.waitForIdle(); Thread.sleep(100) }
                if (!t.onAllNodesWithTagExists(tag)) return
                println("startup prompt `$tag` still showing after click ${attempt + 1}")
            }
            throw RunnerError("the startup prompt `$tag` did not go away after 5 clicks")
        }
        click(if (hasHorizon) "startup.horizon.yes" else "startup.horizon.no")
        click(if (isMoving) "startup.moving.moving" else "startup.moving.static")
        if (hasHorizon) click(if (isMoving) "startup.selectmovinghorizons.no" else "startup.selecthorizon.no")

        // Mode choice defaults to automatic; the auto-selective toggle under it makes it auto selective; the selective row is selective.
        waitFor(t, "the removal prompt", UI_TIMEOUT_MS) { t.onAllNodesWithTagExists("startup.removal.start") }
        when (cleanMethod) {
            "auto" -> Unit
            "autoSelective" -> t.onNodeWithTag("startup.removal.autoselective").performClick()
            "selective" -> t.onNodeWithTag("startup.removal.selective").performClick()
            else -> throw RunnerError("unknown clean method $cleanMethod")
        }
        // Optional, for a runner too small for the default: detect keypoints at 1/<divisor> size. Written into the session config
        // as the startup question does, and waited for.
        System.getenv("STAR_GHERKIN_DESKTOP_KEYPOINT_DIVISOR")?.toDoubleOrNull()?.let { divisor ->
            model.setKeypointDivisor(divisor)
            val wrote = System.nanoTime() + UI_TIMEOUT_MS * 1_000_000
            while (model.sessions.session.value?.config?.alignmentKeypointDetectionDivisor != divisor) {
                if (System.nanoTime() > wrote) throw RunnerError("the keypoint divisor $divisor was not written to the session config")
                Thread.sleep(50)
            }
            println("keypoint divisor set to $divisor")
        }
    }

    /** Start processing → "render a video afterwards?" per the feature → wait for the run (and the render) to finish. */
    private fun processEveryFrame(t: ComposeUiTest) {
        val model = vm ?: throw RunnerError("neither \"I open the sequence\" nor \"I import the video\" has run")
        // The removal card is taller than the window and scrolls: Automatic shows the auto-selective toggle and its text, and on a 12 MP
        // sequence on a small runner the speed settings open by themselves (about 280px), which put Start at y=1110 in a 1100px window.
        // A click lands by coordinates and one outside the window is lost, so the run never started and this waited out the whole timeout
        // below. Selective hides the extra rows, which is the one feature that always got through.
        t.onNodeWithTag("startup.removal.start").performScrollTo().performClick()
        waitFor(t, "the render-after prompt", UI_TIMEOUT_MS) { t.onAllNodesWithTagExists("prompt.pre.no") }
        t.onNodeWithTag(if (rendersVideo) "prompt.pre.yes" else "prompt.pre.no").performClick()
        if (rendersVideo) {
            // Yes leads to the render options, which "Use These Settings" confirms with what they start at.
            waitFor(t, "the render options", UI_TIMEOUT_MS) { t.onAllNodesWithTagExists("prompt.options.confirm") }
            t.onNodeWithTag("prompt.options.confirm").performClick()
        }

        // "<complete>/<total>/<running|idle>", set on the left panel's progress line. Finished: every frame complete and the run over.
        waitForProcessing(t, model)
    }

    /**
     * Waits for the run without drawing. The wait used to be waitUntil + fetchSemanticsNodes, which renders every poll, and on the Windows
     * runner a render sat in Skia _nDrawPicture until the RENDER WEDGE watchdog halted the JVM. The test needs only frame counts, which are
     * plain view-model state (the same numbers the left panel publishes), so the main clock is held off and nothing is composed until the end.
     */
    private fun waitForProcessing(t: ComposeUiTest, model: AppViewModel) {
        var last = "(none)"
        var lastDump = 0L
        val stall = ProgressStall(STALL_LIMIT_MS * 1_000_000)
        val deadline = System.nanoTime() + PROCESS_TIMEOUT_MS * 1_000_000
        t.mainClock.autoAdvance = false
        try {
            while (true) {
                watchdog?.polled()
                model.error.value?.let { throw RunnerError("the app reported an error while processing: $it") }
                // A dead engine (killed by the OS, say for memory) never finishes the run: without this the wait sits out its whole timeout.
                model.engineDown.value?.let { throw RunnerError("the engine stopped while processing: $it") }
                val svm = (model.screen.value as? AppScreen.Sequence)?.vm
                val counts = svm?.let { FrameStateCounts(it.frameStates.value, it.frameCount) }
                val state = if (svm != null && counts != null) processingState(counts.complete, svm.frameCount, svm.isProcessing.value) else null
                // A run that has stopped moving (the Windows runner sat at 0/19/running for the whole timeout) fails here, not 50 minutes on.
                stall.observe(state)
                if (state == null) {
                    if (System.nanoTime() - lastDump > 20_000_000_000L) { lastDump = System.nanoTime(); println("no sequence screen yet (screen ${model.screen.value})") }
                } else {
                    if (state != last) println("progress: $state")
                    last = state
                    val (complete, total, running) = state.split("/")
                    // An auto selective frame is complete once its final is written (StarCore's finishAuto sets it, as finishSelective does), so the run
                    // ends N/N here as it does for every other clean method. It used to stop at 0/N and this clicked Render All Frames to finish (L5).
                    if (total.toInt() > 0 && complete == total && running == "idle") {
                        completeFrames = complete.toInt()
                        break
                    }
                }
                if (System.nanoTime() > deadline) throw RunnerError("timed out after ${PROCESS_TIMEOUT_MS / 1000}s waiting for processing to finish last progress: $last")
                Thread.sleep(250)
            }
        } finally {
            t.mainClock.autoAdvance = true
        }
        t.waitForIdle()
    }

    /** Processing answered Yes to the render prompt; the render starts by itself with the default settings. Waits for it to succeed. */
    private fun renderOutputVideo(t: ComposeUiTest) {
        val model = vm ?: throw RunnerError("nothing has been opened")
        if (!rendersVideo) throw RunnerError("the render prompt was answered No")
        waitFor(t, "the video render to finish", RENDER_TIMEOUT_MS, { "render state: ${model.renderState.value}" }) {
            when (val s = model.renderState.value) {
                is RenderState.Failed -> throw RunnerError("rendering the video failed: ${s.message}")
                is RenderState.Succeeded -> true
                else -> false
            }
        }
    }

    // ---- removal checks (star-removal-verify) ----
    // Same verifier, flags and vacuous-green guards as cli/Tests/GherkinTests/CliFeatureRunner.swift, run as a subprocess.

    /** The clean method the feature asked for, in the removal verifier's spelling. */
    private fun removalMethod(): String = when (clean) {
        "auto" -> "automatic:false"
        "autoSelective" -> "automatic:true"
        "selective" -> "selective"
        else -> throw RunnerError("no clean method step ran before the open step")
    }

    private fun removalVerifierBinary(): File {
        val exe = if (System.getProperty("os.name").startsWith("Windows")) "star-removal-verify.exe" else "star-removal-verify"
        val f = System.getenv("STAR_REMOVAL_VERIFY")?.takeIf { it.isNotEmpty() }?.let { File(it) }
            ?: File(repoRoot(), "trail_tools/.build/release/$exe")
        if (!f.isFile) throw RunnerError("no star-removal-verify at $f: run `swift build -c release --package-path trail_tools`, or set STAR_REMOVAL_VERIFY")
        return f
    }

    private fun labelsJson(): JsonObject {
        val labels = File(sequenceCopy, "labels.json")
        if (!labels.isFile) throw RunnerError("no labels.json in the sequence: $labels")
        return JsonParser.parseString(labels.readText()).asJsonObject
    }

    /** Runs the verifier. Reports go in the scratch directory as `report-removal-*`, which `saveArtifacts` copies out for CI. */
    private fun runRemovalVerifier(extra: List<String>, reportName: String): JsonObject {
        if (completeFrames < 0) throw RunnerError("\"I process every frame\" has not run")
        val report = File(scratch, "report-removal-$reportName.json")
        val crops = File(scratch, "report-removal-$reportName-crops")
        val args = listOf(
            removalVerifierBinary().absolutePath,
            "--input", sequenceCopy.absolutePath, "--output", outputFrames().absolutePath,
            "--labels", File(sequenceCopy, "labels.json").absolutePath,
            "--thresholds", File(repoRoot(), "gherkin/removal-thresholds.json").absolutePath,
            "--clean-method", removalMethod(), "--dataset", sequenceCopy.name,
            "--skip-unmeasurable", "--report", report.absolutePath, "--crops", crops.absolutePath,
        ) + extra
        val p = ProcessBuilder(args).redirectErrorStream(true).start()
        val text = p.inputStream.bufferedReader().readText()
        val status = p.waitFor()
        println(text.lines().takeLast(12).joinToString("\n"))
        if (status != 0) {
            throw RunnerError("star-removal-verify exited $status for \"${feature.id}\"\n" + text.lines().takeLast(30).joinToString("\n") +
                "\nreport: $report\ncrops: $crops")
        }
        return JsonParser.parseString(report.readText()).asJsonObject
    }

    private fun trailsRemoved(trailClass: String) {
        val expected = labelsJson().getAsJsonObject("frames").entrySet().sumOf { (_, objs) ->
            objs.asJsonArray.count {
                val o = it.asJsonObject
                o.get("class")?.asString == trailClass && o.get("confirmed")?.asBoolean == true
            }
        }
        // Per-object verdicts differ between platforms, and selective leaves most faint labelled streaks alone by design (BUGS.md BUG-004);
        // automatic:true is judged by the fraction removed plus pinned objects. See the cli runner.
        val pinsFile = File(repoRoot(), "gherkin/removal-pins.json")
        val pinned = JsonParser.parseString(pinsFile.readText()).asJsonObject.getAsJsonArray("pins").size()
        val extra = mutableListOf("--expect", "$trailClass=removed")
        val method = removalMethod()
        when (method) {
            "selective" -> extra += listOf("--pins-only", "--pins", pinsFile.absolutePath)
            "automatic:true" -> extra += listOf("--aggregate", "--pins", pinsFile.absolutePath)
        }
        val report = runRemovalVerifier(extra, "${trailClass}s-removed")
        // not vacuous: the verifier must have looked at every confirmed object of this class
        val summary = report.getAsJsonObject("summary")
        val objects = summary?.get("objects")?.asInt ?: -1
        if (expected <= 0) throw RunnerError("labels.json has no confirmed $trailClass objects: the step would check nothing")
        if (objects != expected) throw RunnerError("the verifier checked $objects $trailClass objects, labels.json has $expected confirmed: refusing to pass")
        if (method != "automatic:false") {
            val checked = summary.get("pinsChecked")?.asInt ?: -1
            if (checked != pinned) throw RunnerError("the verifier checked $checked pinned objects, removal-pins.json has $pinned: refusing to pass")
        }
        val measured = (summary.get("passed")?.asInt ?: 0) + (summary.get("failed")?.asInt ?: 0)
        if (measured <= 0) throw RunnerError("no $trailClass object was measurable: refusing to pass")
    }

    private fun nothingElseChanged() {
        if (removalMethod() != "selective") throw RunnerError("\"nothing outside the labelled trails changed\" is only valid with the selective clean method")
        val report = runRemovalVerifier(listOf("--unchanged-outside"), "unchanged-outside")
        val frames = outputFrames().listFiles { f -> f.isFile && !f.name.startsWith(".") }.orEmpty().size
        val covered = report.getAsJsonObject("collateral")?.size() ?: 0
        if (frames <= 0 || covered != frames) throw RunnerError("the unchanged-outside check covered $covered frames, Star wrote $frames: refusing to pass")
        if (report.get("collateralStatus")?.asString != "pass") throw RunnerError("the unchanged-outside check did not pass (status ${report.get("collateralStatus")})")
    }

    private fun starsPreserved() {
        val report = runRemovalVerifier(listOf("--stars"), "stars")
        val frames = outputFrames().listFiles { f -> f.isFile && !f.name.startsWith(".") }.orEmpty().size
        val stars = report.getAsJsonObject("stars")?.size() ?: 0
        if (frames <= 0 || stars != frames) throw RunnerError("the star check covered $stars frames, Star wrote $frames: refusing to pass")
    }

    // ---- validation: removal_tools/star-output-verify, the one tool every client uses ----

    private fun verifyBinary(): File {
        (System.getenv("STAR_OUTPUT_VERIFY_PATH") ?: "").takeIf { it.isNotEmpty() }?.let {
            return File(it).also { f -> if (!f.canExecute()) throw RunnerError("STAR_OUTPUT_VERIFY_PATH is not an executable: $it") }
        }
        val name = if (System.getProperty("os.name").lowercase().contains("win")) "star-output-verify.exe" else "star-output-verify"
        val exe = File(repoRoot(), "removal_tools/.build/release/$name")
        if (!exe.canExecute()) throw RunnerError("no validator at $exe: run `swift build -c release --package-path removal_tools`, or set STAR_OUTPUT_VERIFY_PATH")
        return exe
    }

    private fun verify(vararg args: String) {
        val process = ProcessBuilder(listOf(verifyBinary().absolutePath) + args.toList() + listOf("--report", File(scratch, "report-${args[0]}.json").absolutePath))
            .redirectErrorStream(true).start()
        val text = process.inputStream.bufferedReader().readText()
        val status = process.waitFor()
        val lines = text.lines()
        println(if (lines.size > 40) (lines.take(10) + "…" + lines.takeLast(10)).joinToString("\n") else text)
        if (status != 0) throw RunnerError("star-output-verify ${args[0]} failed:\n$text")
    }

    private fun session() = vm?.sessions?.session?.value ?: throw RunnerError("no open session")

    /** The directory processing wrote the final frames to: `<outputPath>/<sequence name>-star-v-<version>`. */
    private fun outputFrames(): File {
        val config = session().config
        val outDirs = File(config.outputPath).listFiles { f -> f.isDirectory && f.name.startsWith("${inputFrames.name}-star-v-") }.orEmpty()
        if (outDirs.size != 1) throw RunnerError("expected one output directory under ${config.outputPath}, found ${outDirs.map { it.name }}")
        return outDirs[0]
    }

    private fun usedRequestedSettings(t: ComposeUiTest) {
        val (hasHorizon, isMoving, cleanMethod) = requireSettings()
        val info = session()
        val config = info.configJsonPath.ifEmpty { "${info.scratchSessionDir}/config.json" }
        verify("settings", "--config", config, "--horizon", if (hasHorizon) "yes" else "no",
            "--camera", if (isMoving) "moving" else "static", "--clean", cleanMethod)
    }

    private fun everyFrameOutput(t: ComposeUiTest) {
        if (completeFrames < 0) throw RunnerError("\"I process every frame\" has not run")
        val args = mutableListOf("frames", "--input-dir", inputFrames.absolutePath, "--output-dir", outputFrames().absolutePath)
        sourceVideo?.let { args += listOf("--video", it.absolutePath) }
        verify(*args.toTypedArray())
    }

    private fun outputKeepsFormat(t: ComposeUiTest) =
        verify("format", "--input-dir", inputFrames.absolutePath, "--output-dir", outputFrames().absolutePath)

    private fun processedIn(mode: String) {
        val args = mutableListOf("mode", "--mode", mode, "--input-dir", inputFrames.absolutePath, "--output-dir", outputFrames().absolutePath,
            "--thresholds", File(repoRoot(), "removal_tools/thresholds.json").absolutePath)
        if (mode == "autoSelective") args += listOf("--config", session().let { it.configJsonPath.ifEmpty { "${it.scratchSessionDir}/config.json" } })
        if (System.getenv("STAR_GHERKIN_REPORT_ONLY") != null) args += "--report-only"
        verify(*args.toTypedArray())
    }

    private fun outputVideoMatches(t: ComposeUiTest) {
        val model = vm ?: throw RunnerError("nothing has been opened")
        val rendered = (model.renderState.value as? RenderState.Succeeded)?.path ?: throw RunnerError("no rendered video: ${model.renderState.value}")
        // the imported video's settings, else Config's defaults (ProRes, 30 fps)
        verify("video", "--video", rendered, "--output-dir", outputFrames().absolutePath, "--frame-rate", "30/1",
            "--codec", if (sourceVideo == null) "prores" else "h264")
    }

    /** The engine's warnings: nothing in the banner and nothing critical. */
    private fun noProblems(t: ComposeUiTest) {
        val model = vm ?: throw RunnerError("nothing has been opened")
        val w = model.warningState.value
        // A warning about a state that passes by itself (memory is low and star is waiting for it to free up) says something about the
        // machine, not about the run: a 7GB hosted runner raises it on every TIFF feature. Anything else is a problem.
        val banner = w.banner?.takeUnless { com.star.desktop.domain.WarningRouting.passes(it.warning) }
        assertTrue(banner == null && w.critical == null, "star reported warnings: banner=${w.banner}, critical=${w.critical}")
    }

    /**
     * What is running when a wait gives up, for the failure message: an open that hangs after the frame count is read is either ffmpeg
     * or the engine waiting on it, and which one is the whole question. Best effort, and only where `ps` exists.
     */
    private fun processSnapshot(): String = runCatching {
        val p = ProcessBuilder("ps", "-axo", "pid,ppid,stat,etime,pcpu,rss,command").redirectErrorStream(true).start()
        val lines = p.inputStream.bufferedReader().readLines()
        p.waitFor()
        "processes:\n" + (lines.take(1) + lines.filter { Regex("ffmpeg|ffprobe|stard").containsMatchIn(it) && !it.contains("ps -axo") }).joinToString("\n")
    }.getOrDefault("(no process snapshot: ps is not available)")

    /** Copies the validator's reports and the run's config.json to `$STAR_GHERKIN_ARTIFACTS/<feature>` for CI to upload. */
    private fun saveArtifacts(feature: Feature) {
        val dir = System.getenv("STAR_GHERKIN_ARTIFACTS")?.takeIf { it.isNotEmpty() } ?: return
        val dest = File(dir, feature.id).apply { mkdirs() }
        scratch.listFiles { f -> f.name.startsWith("report-") }.orEmpty().forEach { it.copyRecursively(File(dest, it.name), overwrite = true) }
        val _ = runCatching {
            val info = vm?.sessions?.session?.value
            val config = File(info?.configJsonPath?.ifEmpty { "${info.scratchSessionDir}/config.json" } ?: return@runCatching)
            if (config.isFile) config.copyTo(File(dest, "config.json"), overwrite = true)
        }
    }

    // ---- the start screen, the preferences, the menu and the windows ----

    /** The start screen, as the app launches: no sequence, and the preferences the earlier steps left in the scratch home. */
    private fun startWithNoSequence(t: ComposeUiTest) {
        showApp(t, newModel())
    }

    private fun preferencesFile() = File(System.getProperty("user.home"), ".star.userprefs.json")

    /** `n` recently opened sequences in the preferences the app will start from (each a config.json that exists: one that does not is dropped). */
    private fun seedRecents(n: Int) {
        val entries = JsonObject()
        for (i in 1..n) {
            val config = File(File(scratch, "recent$i").apply { mkdirs() }, "config.json").apply { writeText("{}") }
            entries.addProperty(config.absolutePath, 10L * i)
        }
        preferencesFile().writeText(JsonObject().apply { add("recentlyOpenedSequencelist", entries) }.toString())
    }

    /** The bytes of a file of `gherkin/ui/fixtures/prefs/`. */
    private fun fixtureBytes(name: String): ByteArray = File(repoRoot(), "gherkin/ui/fixtures/prefs/$name.json").readBytes()

    /** The preferences the app will start from are this file, as it is. */
    private fun seedPreferences(fixture: String) = preferencesFile().writeBytes(fixtureBytes(fixture))

    /** The file has not been touched for a few seconds, which is longer than the app takes to write one it means to write. */
    private fun expectPreferencesUnchanged(fixture: String) {
        val expected = fixtureBytes(fixture)
        val deadline = System.nanoTime() + 4_000_000_000L
        do {
            if (!preferencesFile().readBytes().contentEquals(expected)) throw RunnerError("the preferences file is not the fixture \"$fixture\" any more")
            Thread.sleep(500)
        } while (System.nanoTime() < deadline)
    }

    private fun expectPreferencesKey(t: ComposeUiTest, key: String) {
        fun has() = runCatching { JsonParser.parseString(preferencesFile().readText()).asJsonObject.has(key) }.getOrDefault(false)
        waitFor(t, "the preferences file to have the key \"$key\"", 15_000) { has() }
    }

    private fun expectUndecodableCopy(t: ComposeUiTest, fixture: String) {
        val copy = File(preferencesFile().path + ".undecodable")
        val expected = fixtureBytes(fixture)
        waitFor(t, "a copy of the unreadable preferences file beside it", 15_000) { copy.isFile && copy.readBytes().contentEquals(expected) }
    }

    private fun recentCount(): Int? = runCatching {
        JsonParser.parseString(preferencesFile().readText()).asJsonObject.getAsJsonObject("recentlyOpenedSequencelist")?.size() ?: 0
    }.getOrNull()

    private fun expectRecents(t: ComposeUiTest, n: Int) {
        waitFor(t, "the preferences file to list $n recent sequences", 15_000, { "(it lists ${recentCount()})" }) { recentCount() == n }
    }

    /** The command's menu title and item label, in English: from `gherkin/ui/commands.json` and the catalogue. */
    private fun menuItem(command: String): Pair<String, String> {
        val table = JsonParser.parseString(File(repoRoot(), "gherkin/ui/commands.json").readText()).asJsonObject
        val entry = table.getAsJsonArray("commands").map { it.asJsonObject }.firstOrNull { it["id"].asString == command }
            ?: throw RunnerError("no command \"$command\" in gherkin/ui/commands.json")
        val titleKey = table.getAsJsonObject("menus")[entry["menu"].asString].asString
        return com.star.desktop.i18n.localized(titleKey) to com.star.desktop.i18n.localized(entry["label"].asString)
    }

    /** The menu's item for the command, or null while there is no app or the menu does not have it. The menus are read on the UI thread, as composition reads what they enable on. */
    private fun findMenuCommand(t: ComposeUiTest, command: String): MenuEntry.Command? {
        val (title, label) = menuItem(command)
        val model = vm ?: return null
        return t.runOnUiThread { starMenusNow(model) }.firstOrNull { it.title == title }?.entries?.filterIsInstance<MenuEntry.Command>()?.firstOrNull { it.label == label }
    }

    /** The work-in-progress question, if it comes up within a few seconds: its red button is pressed. Not being asked is fine. */
    private fun confirmClosingIfAsked(t: ComposeUiTest) {
        val asked = runCatching { waitFor(t, "the close question", 6_000) { t.onAllNodesWithTagExists("closeconfirm.confirm") } }.isSuccess
        if (asked) { t.onAllNodes(hasTestTag("closeconfirm.confirm"))[0].performClick(); t.waitForIdle() }
    }

    /** The config.json of the processed copy the feature opens. */
    private var processedConfig: File? = null

    /**
     * A relocated copy, in the scratch directory, of the processed sequence the cli made once (`gherkin/ui/make-processed-fixture.sh`: it runs the cli
     * over the sequence the first time it is asked, which takes minutes, and finds it afterwards). The copy's json files that hold the old absolute
     * path (the config.json among them) are rewritten to hold the new one.
     */
    private fun processedCopyStep() {
        val source = resolveSequence(param("sequence"))
        val script = File(repoRoot(), "gherkin/ui/make-processed-fixture.sh")
        // A machine without a built cli builds it (the script's STAR_CLI_BUILD): the first feature of a run that needs the processed sequence waits for that.
        val isWindows = System.getProperty("os.name").startsWith("Windows")
        val builder = ProcessBuilder(bashExecutable(isWindows), script.path, source.path)
        builder.environment().putIfAbsent("STAR_CLI_BUILD", "1")
        val process = builder.start()
        // The script's stderr (its own messages, the cli build) is read as it comes, passed on to the log, and its tail goes into the error: an inherited
        // stderr never reached the CI log of the Gradle test worker, which left a script that exited at once with nothing to say why.
        val errTail = ArrayDeque<String>()
        val errReader = Thread {
            process.errorStream.bufferedReader().forEachLine { line ->
                System.out.println("processed fixture: $line")
                synchronized(errTail) { errTail.addLast(line); if (errTail.size > 40) errTail.removeFirst() }
            }
        }.apply { isDaemon = true; start() }
        val printed = process.inputStream.bufferedReader().readText().lines().lastOrNull { it.isNotBlank() }?.trim()
        val exit = process.waitFor()
        errReader.join(5_000)
        if (exit != 0 || printed == null) {
            val said = synchronized(errTail) { errTail.joinToString("\n") }
            throw RunnerError("could not make the processed sequence (the script exited $exit, printed ${printed ?: "nothing"}); its stderr:\n$said")
        }
        val target = File(scratch, "processed")
        val fixture = nativeFixturePath(printed, isWindows)
        copyKeepingTimes(File(fixture), target)
        relocateJsonFiles(target, fixture, target.path)
        processedConfig = File(target, "input/star_temp_${source.name}/config.json")
    }

    /**
     * Copies a tree keeping every file's modification time. star compares input-frame size and mtime against the stored record, so a copy
     * that resets mtimes reads as "input frames changed" and the opened sequence rebuilds every stage.
     */
    private fun copyKeepingTimes(src: File, dst: File) {
        if (src.isDirectory) {
            dst.mkdirs()
            src.listFiles().orEmpty().forEach { copyKeepingTimes(it, File(dst, it.name)) }
            dst.setLastModified(src.lastModified())
        } else {
            java.nio.file.Files.copy(src.toPath(), dst.toPath(), java.nio.file.StandardCopyOption.COPY_ATTRIBUTES)
        }
    }

    /** The run marker `plantRunMarker` wrote, which `run()` deletes at the end whatever the result (stard may already have consumed it). */
    private var plantedMarker: File? = null

    /**
     * A run marker for the processed copy, as a run that was killed leaves one: a pid no process has and a heartbeat long past, so stard finds it
     * abandoned when it starts, and tells the app after Hello, with Restart Now (the config.json exists). It goes in STAR_RUN_MARKER_DIR, which the
     * Gradle test task sets and the daemon (a child of this JVM) inherits, so it must be written before the view model starts the engine.
     */
    private fun plantRunMarker() {
        val config = processedConfig ?: throw RunnerError("\"a processed copy of the sequence\" has not run")
        val dir = System.getenv("STAR_RUN_MARKER_DIR")?.takeIf { it.isNotBlank() }
            ?: throw RunnerError("STAR_RUN_MARKER_DIR is not set: the Gradle gherkinTest task sets it, and stard reads its run markers from there")
        val marker = File(dir, "stard-999999-uiRestartNow.json")
        marker.parentFile.mkdirs()
        marker.writeText(
            """{"formatVersion":1,"id":"stard-999999-uiRestartNow","client":"stard","starVersion":"1.0.0","pid":999999,
               |"startedAt":"2026-10-13T10:00:00Z","heartbeatAt":"2026-10-13T10:05:00Z","hostPhysicalMemoryBytes":17179869184,
               |"sequenceName":"${config.parentFile.name}","sequencePath":${Gson().toJson(config.parentFile.path)},
               |"resumeConfigPath":${Gson().toJson(config.path)},"frameCount":10,"framesCompleted":4,"peakFootprintBytes":0}""".trimMargin(),
        )
        plantedMarker = marker
    }

    /** Opens the processed copy as Load Config does; the reopened sequence says where it left off, which the feature closes. */
    private fun openProcessedCopy(t: ComposeUiTest) {
        val config = processedConfig ?: throw RunnerError("\"a processed copy of the sequence\" has not run")
        val model = newModel()
        model.openConfig(config.path)
        finishOpening(t, model, answer = false)
    }

    /** The menu is in the menu bar, or not: the title is the catalogue's text for the key `gherkin/ui/commands.json` gives the menu. */
    private fun expectMenu(t: ComposeUiTest, menu: String, there: Boolean) {
        val table = JsonParser.parseString(File(repoRoot(), "gherkin/ui/commands.json").readText()).asJsonObject
        val titleKey = table.getAsJsonObject("menus")[menu]?.asString ?: throw RunnerError("no menu \"$menu\" in gherkin/ui/commands.json")
        val title = com.star.desktop.i18n.localized(titleKey)
        fun isThere(): Boolean {
            val model = vm ?: return false
            return t.runOnUiThread { starMenusNow(model) }.any { it.title == title }
        }
        waitFor(t, "the \"$title\" menu to be ${if (there) "in" else "out of"} the menu bar", 20_000) { isThere() == there }
    }

    private fun expectMenuCommand(t: ComposeUiTest, command: String, enabled: Boolean) {
        waitFor(t, "the menu command \"$command\" to be ${if (enabled) "enabled" else "disabled"}", 20_000,
            { "(${findMenuCommand(t, command)?.let { if (it.enabled) "it is enabled" else "it is disabled" } ?: "there is no such item"})" }) {
            findMenuCommand(t, command)?.enabled == enabled
        }
    }

    /** Chooses the item as a click on the menu would: what its handler does. A disabled item cannot be chosen, as in a menu. */
    private fun chooseMenuCommand(t: ComposeUiTest, command: String) {
        expectMenuCommand(t, command, enabled = true)
        val item = findMenuCommand(t, command) ?: throw RunnerError("no menu item for \"$command\"")
        t.runOnUiThread { item.onClick() }
        t.waitForIdle()
    }

    /** A secondary window is open when the flag `Main.kt` shows its `Window` for says so. */
    private fun windowIsOpen(name: String): Boolean {
        val model = vm ?: throw RunnerError("no app is running")
        return when (name) {
            "debug" -> model.showDebugWindow.value
            "outlier" -> model.showOutlierWindow.value
            "alignment" -> model.showAlignmentWindow.value
            "blob" -> model.showBlobWindow.value
            else -> throw RunnerError("no window called \"$name\" (debug, outlier, alignment or blob)")
        }
    }

    /** The window's title is [title] (waited for): `Main.kt`'s title for the outlier window, by the function it calls, from the same state. */
    private fun expectWindowTitled(t: ComposeUiTest, name: String, title: String) {
        if (name != "outlier") throw RunnerError("no window called \"$name\" with a title to read (outlier)")
        val model = vm ?: throw RunnerError("no app is running")
        fun now(): String? {
            if (!model.showOutlierWindow.value) return null
            val svm = (model.screen.value as? AppScreen.Sequence)?.vm ?: return null
            return com.star.desktop.ui.windows.outlierWindowTitle(svm.infoRows.value?.frameIndex, svm.currentIndex.value)
        }
        waitFor(t, "the $name window to be titled \"$title\"", 15_000, detail = { "(it is titled ${now()})" }) { now() == title }
    }

    private fun expectWindow(t: ComposeUiTest, name: String, open: Boolean) {
        waitFor(t, "the $name window to be ${if (open) "open" else "closed"}", 15_000) { windowIsOpen(name) == open }
    }

    // ---- the parity gallery ----

    /** What the AWT preferences handler of `Main.kt` calls (a Mac's Preferences item; the test host has no menu bar). */
    private fun openPreferences(t: ComposeUiTest) {
        val model = vm ?: throw RunnerError("no app is running")
        t.runOnUiThread { model.openPreferences() }
        t.waitForIdle()
    }

    /** The start screen with the question that asks where a chosen image sequence's files go up, as the Load Image Sequence button leads to. */
    private fun openCopiedSequenceAtItsLocationQuestion(t: ComposeUiTest) {
        if (!::sequenceCopy.isInitialized) throw RunnerError("\"a fresh copy of the sequence\" has not run")
        val model = newModel()
        showApp(t, model)
        t.runOnUiThread { model.requestSequence(sequenceCopy.absolutePath) }
        waitFor(t, "the sequence location question", UI_TIMEOUT_MS) { t.onAllNodesWithTagExists("sequencelocation.open") }
    }

    /**
     * The ffmpeg to make a test video with: `$STAR_FFMPEG_DIR/ffmpeg[.exe]` (what CI exports), else the one in `<repo>/external_binaries/bin`,
     * else whatever is on the PATH. Windows builds are `ffmpeg.exe`.
     */
    private fun ffmpegExecutable(): File {
        val name = if (System.getProperty("os.name").lowercase().contains("win")) "ffmpeg.exe" else "ffmpeg"
        val dirs = listOfNotNull(System.getenv("STAR_FFMPEG_DIR")?.takeIf { it.isNotEmpty() }?.let { File(it) }, File(repoRoot(), "external_binaries/bin"))
        return dirs.map { File(it, name) }.firstOrNull { it.isFile } ?: File(name)
    }

    /**
     * A concat-demuxer list of the frames at 5 fps (0.2 s each), written to [name] in the scratch folder. The concat demuxer drops the duration of
     * the last file, so that one is listed again without one (an `-frames:v` keeps that repeat out of a video, or it is one frame more).
     */
    private fun writeConcatList(frames: List<File>, name: String): File {
        val list = File(scratch, name)
        fun entry(f: File) = "file '${f.absolutePath.replace('\\', '/')}'"
        list.writeText(frames.joinToString("") { "${entry(it)}\nduration 0.2\n" } + entry(frames.last()) + "\n")
        return list
    }

    /**
     * A short video made from the copied sequence's frames with the bundled ffmpeg: 5 fps, the frames in name order. The frames go in through a
     * concat list, not `-pattern_type glob`, which the Windows ffmpeg build does not have.
     */
    private fun makeVideoOfCopiedSequence(): File {
        if (!::sequenceCopy.isInitialized) throw RunnerError("\"a fresh copy of the sequence\" has not run")
        val frames = (sequenceCopy.listFiles { f -> f.isFile && f.name.endsWith(".jpg") } ?: emptyArray()).sortedBy { it.name }
        if (frames.isEmpty()) throw RunnerError("no .jpg frames in $sequenceCopy to make a video from")
        val list = writeConcatList(frames, "gallery-video-frames.txt")
        val video = File(scratch, "gallery-video.mp4")
        val process = ProcessBuilder(
            ffmpegExecutable().path, "-y", "-loglevel", "error", "-f", "concat", "-safe", "0", "-i", list.path,
            "-vf", "scale=1280:-2", "-r", "5", "-frames:v", "${frames.size}", "-c:v", "libx264", "-pix_fmt", "yuv420p", video.path,
        ).redirectErrorStream(true).start()
        val log = process.inputStream.bufferedReader().readText()
        if (process.waitFor() != 0 || !video.isFile) throw RunnerError("could not make a video from $sequenceCopy: $log")
        return video
    }

    /** A short video made from the copied sequence's frames, opened as Load Video opens one: the import dialog comes up. */
    private fun openVideoAtItsImportDialog(t: ComposeUiTest) {
        val video = makeVideoOfCopiedSequence()
        val model = newModel()
        showApp(t, model)
        t.runOnUiThread { model.openVideo(video.absolutePath) }
        waitFor(t, "the video import dialog", UI_TIMEOUT_MS) { t.onAllNodesWithTagExists("videoimport.import") }
    }

    /** The folder the long video's frames are extracted into: beside the video, named for it (the daemon's rule, as in [importVideo]). */
    private val longVideoFrames: File get() = File(scratch, "long-video")

    /**
     * A video of 1900 frames (4K, about 13 s to extract on this Mac, where a click lands within 2 s), made from the copied sequence's frames with the bundled ffmpeg (scaled to 3840 wide, the 19 frames looped), imported
     * in the foreground as a user does (JPEG, "extract in the background" off), so that the loading screen with its Cancel is what is on screen
     * while the frames are extracted. Stops once Import has been pressed.
     */
    private fun startLongVideoImport(t: ComposeUiTest) {
        if (!::sequenceCopy.isInitialized) throw RunnerError("\"a fresh copy of the sequence\" has not run")
        val video = File(scratch, "long-video.mp4")
        val jpgs = (sequenceCopy.listFiles { f -> f.isFile && f.extension.lowercase() == "jpg" } ?: emptyArray()).sortedBy { it.name }
        if (jpgs.isEmpty()) throw RunnerError("no jpg frames in $sequenceCopy to make a video from")
        val frames = jpgs.size
        // a concat list, not `-pattern_type glob`, which the Windows ffmpeg build does not have
        val list = writeConcatList(jpgs, "long-video-frames.txt")
        val process = ProcessBuilder(
            ffmpegExecutable().path, "-y", "-loglevel", "error", "-f", "concat", "-safe", "0", "-i", list.path,
            "-vf", "scale=3840:-2,loop=loop=${LONG_VIDEO_LOOPS}:size=$frames:start=0", "-r", "5",
            "-c:v", "libx264", "-preset", "ultrafast", "-crf", "40", "-pix_fmt", "yuv420p", video.path,
        ).redirectErrorStream(true).start()
        val log = process.inputStream.bufferedReader().readText()
        if (process.waitFor() != 0 || !video.isFile) throw RunnerError("could not make a video from $sequenceCopy: $log")
        val model = newModel()
        showApp(t, model)
        t.runOnUiThread { model.openVideo(video.absolutePath) }
        waitFor(t, "the video import dialog", UI_TIMEOUT_MS) { t.onAllNodesWithTagExists("videoimport.import") }
        t.onNodeWithTag("videoimport.format.jpeg").performClick()
        // "Extract video in background" is on for a video the probe finds cheap to reach: off, so that the whole extraction is the loading screen.
        val background = "videoimport.background"
        if (t.onAllNodesWithTagExists(background) && semanticsOf(t, background)?.getOrNull(SemanticsProperties.ToggleableState) == ToggleableState.On) {
            t.onNodeWithTag(background).performClick()
        }
        t.onNodeWithTag("videoimport.import").performClick()
    }

    /** Frames of the long video are on disk: the extraction has begun (so a folder found gone later was taken back, not never made). */
    private fun expectVideoFramesBeingExtracted(t: ComposeUiTest) {
        waitFor(t, "frames to be extracted into $longVideoFrames", 120_000, { "(${longVideoFrames.list()?.size ?: "no folder"})" }) {
            (longVideoFrames.list()?.size ?: 0) >= 5
        }
    }

    private fun expectVideoFramesGone(t: ComposeUiTest) {
        waitFor(t, "$longVideoFrames to be gone", 30_000, { "(left: ${longVideoFrames.list()?.sorted()?.take(8)} of ${longVideoFrames.list()?.size ?: 0})" }) { !longVideoFrames.exists() }
    }

    /** What File ▸ Open's chooser answers (the system's own dialog cannot be driven): the processed copy's folder, which leads to the location question. */
    private fun chooserAnswersWithProcessedCopy() {
        if (processedConfig == null) throw RunnerError("\"a processed copy of the sequence\" has not run")
        System.setProperty(com.star.desktop.ui.initial.CHOOSE_PATH_PROPERTY, File(scratch, "processed").path)
    }

    /** The file beside the video that holds its frames back from the second one on (StarCore's `VideoFrameSource.heldFromFrame`). */
    private var extractionHold: File? = null

    /**
     * The video of the copied sequence, imported in the background with every frame but the first held back (a file beside the video, which
     * StarCore's extraction watches), landing on the sequence screen in edit mode without the startup questions.
     */
    private fun openVideoWithExtractionHeld(t: ComposeUiTest) {
        val video = makeVideoOfCopiedSequence()
        val hold = File(video.path + ".hold").also { it.writeText("1") }
        extractionHold = hold
        // autoMode "edit" is what skips the startup questions (and puts the screen in edit mode)
        val model = newModel(mode = "edit")
        showApp(t, model)
        t.runOnUiThread { model.openVideo(video.absolutePath) }
        waitFor(t, "the video import dialog", UI_TIMEOUT_MS) { t.onAllNodesWithTagExists("videoimport.import") }
        turnOnBackgroundExtraction(t)
        clickId(t, "videoimport.import")
        waitFor(t, "the sequence screen", OPEN_TIMEOUT_MS) { t.onAllNodesWithTagExists("frame.number") }
    }

    /**
     * Has the import dialog's "extract in the background" box on, to go to the main screen while the frames are still being extracted. The
     * probe runs here, and its answer both sets the box's default and moves the rows below the estimate, so the box is read and set only after
     * it, the row is pressed through its own action, and Import is not pressed until the box says on: without it, this step would wait for
     * frames it is itself holding back.
     */
    private fun turnOnBackgroundExtraction(t: ComposeUiTest) {
        waitFor(t, "the video probe to answer in the import dialog (before \"videoimport.background\" is set)", UI_TIMEOUT_MS) { t.videoProbeAnswered() }
        t.waitForIdle()
        if (!t.videoBackgroundOn()) t.onNodeWithTag("videoimport.background").performSemanticsAction(SemanticsActions.OnClick)
        waitFor(t, "the \"videoimport.background\" checkbox to be on", UI_TIMEOUT_MS) { t.videoBackgroundOn() }
    }

    /** Lets the held frames come out: removes the file that held them. */
    private fun releaseExtraction(t: ComposeUiTest) {
        val hold = extractionHold ?: throw RunnerError("\"I open a video of the copied sequence with its extraction held\" has not run")
        // On Windows a delete fails while StarCore's extraction has the file open for the instant it reads it: try again, but only for a moment.
        val deadline = System.currentTimeMillis() + 10_000
        while (hold.exists() && !hold.delete()) {
            if (System.currentTimeMillis() > deadline) throw RunnerError("could not remove $hold")
            Thread.sleep(50)
        }
        t.waitForIdle()
    }

    /**
     * Paints a band across the element: one drag from its left edge to its right, at 80% of its height, where the horizon of a frame is. The band
     * is complete when it spans the width, and the painter then starts looking for the horizon in it.
     */
    private fun paintBand(t: ComposeUiTest, id: String) {
        waitFor(t, "\"$id\"", UI_TIMEOUT_MS) { t.onAllNodesWithTagExists(id) }
        t.waitForIdle()
        waitUntilUncovered(t, id)
        t.pointerInPlace(id) {
            val y = height * 0.8f
            val x0 = width * 0.002f
            List(PAINT_STEPS + 1) { Offset(x0 + width * 0.996f / PAINT_STEPS * it, y) }
        }
    }

    /** `<dir>/<client>/<name>.png`, where dir is `STAR_GALLERY_DIR` (the gui's runner reads the same), else `<repo>/.test-data/gallery/latest`. */
    private fun galleryFile(name: String): File {
        val dir = System.getenv("STAR_GALLERY_DIR")?.takeIf { it.isNotEmpty() }?.let { File(it) } ?: File(repoRoot(), ".test-data/gallery/latest")
        return File(File(dir, CLIENT), "$name.png")
    }

    private fun pixels(image: java.awt.image.BufferedImage): IntArray = image.getRGB(0, 0, image.width, image.height, null, 0, image.width)

    /**
     * Saves the main window (the whole 1400 by 1100 root), or with [window] the secondary window of that name drawn at its own size, as a PNG.
     * Frames, thumbnails and the daemon's answers arrive on real threads, not on the test clock, so the capture is repeated until two in a row
     * are the same picture (up to six seconds), and the step fails on a file that is empty.
     */
    private fun saveScreenshot(t: ComposeUiTest, name: String, window: String? = null) {
        val kind = window?.let { SecondaryWindow.named(it) ?: throw RunnerError("no window called \"$it\"") }
        shownWindow.value = kind
        try {
            fun capture(): java.awt.image.BufferedImage {
                // The Debug window follows the log with a `while (true) { delay(200) }`, so the test clock always has work pending and waitForIdle
                // (which captureToImage calls too) never returns while the clock advances itself: its frames are stepped by hand, with it off.
                val following = kind == SecondaryWindow.DEBUG
                if (following) { t.mainClock.autoAdvance = false; repeat(5) { t.mainClock.advanceTimeByFrame() } } else t.waitForIdle()
                try {
                    val node = if (kind != null) t.onNodeWithTag(WINDOW_SHOT_TAG) else t.onAllNodes(isRoot())[0]
                    return node.captureToImage().toAwtImage()
                } finally {
                    if (following) t.mainClock.autoAdvance = true
                }
            }
            var image = capture()
            var steady = 0
            var tries = 0
            while (steady < 2 && tries++ < 30) {
                Thread.sleep(200)
                val next = capture()
                steady = if (pixels(next).contentEquals(pixels(image))) steady + 1 else 0
                image = next
            }
            val file = galleryFile(name)
            file.parentFile.mkdirs()
            javax.imageio.ImageIO.write(image, "png", file)
            println("SCREENSHOT $name -> $file (${image.width}x${image.height})")
            if (file.length() < 1000) throw RunnerError("the screenshot \"$name\" is empty (${file.length()} bytes)")
        } finally {
            shownWindow.value = null
        }
    }

    // ---- waiting ----

    private fun ComposeUiTest.onAllNodesWithTagExists(tag: String): Boolean =
        onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().isNotEmpty()

    /**
     * Waits in real time. Processing runs in `stard` on real threads, not on the test clock, so this is `waitUntil` (which keeps
     * the main clock running and recomposing, `autoAdvance` being on) and never `runTest`'s virtual time.
     */
    private fun waitFor(t: ComposeUiTest, what: String, timeoutMs: Long, detail: () -> String = { "" }, condition: () -> Boolean) {
        // waitUntil's own timeout is measured on the test clock, which does not reliably follow real time while the UI is being
        // redrawn, so the deadline is kept here, in real time.
        val deadline = System.nanoTime() + timeoutMs * 1_000_000
        try {
            t.waitUntil(timeoutMillis = timeoutMs) {
                watchdog?.polled()
                if (condition()) return@waitUntil true
                if (System.nanoTime() > deadline) throw RunnerError("timed out after ${timeoutMs / 1000}s waiting for $what ${detail()}\n" + t.onAllNodes(isRoot()).printToString(80))
                false
            }
        } catch (e: ComposeTimeoutException) {
            // Printing must not hide the timeout, so a failure to print is only a missing tree.
            val tree = runCatching { "${detail()}\n" + t.onAllNodes(isRoot()).printToString(80) }.getOrDefault("")
            throw RunnerError("timed out after ${timeoutMs / 1000}s waiting for $what $tree")
        }
    }

    private companion object {
        const val IDLE_STOPPED_NS = 3_000_000_000L
        const val CLIENT = "desktop"
        const val WINDOW_SHOT_TAG = "gallery.window"
        const val OPEN_TIMEOUT_MS = 10L * 60_000
        const val UI_TIMEOUT_MS = 90_000L
        const val LONG_VIDEO_LOOPS = 99   // the sequence's frames played this many times over again: 19 frames make 1900
        const val DRAG_HALF_PX = 24f   // a drag around a group is a box this far each way from its centre, in pixels
        const val DRAG_STEPS = 8
        const val PAINT_STEPS = 60   // a band painted across a frame is this many pointer moves
        const val PROCESS_TIMEOUT_MS = 50L * 60_000   // auto selective on a 4-core runner took over 25 minutes
        const val STALL_LIMIT_MS = 10L * 60_000   // longest a processing wait may sit on one progress line; see the survey in the commit message
        const val RENDER_TIMEOUT_MS = 10L * 60_000
        const val HANG_MARGIN_MS = 2L * 60_000   // a step is hung this long after the longest wait it contains should have timed out
        // Compose's default limit (1 minute) would cut a whole feature off. Hangs are caught by StepWatchdog and
        // STAR_FEATURE_TIMEOUT_SECONDS, which name the step.
        val FEATURE_TEST_TIMEOUT = 3.hours
        val REMOVAL_ACTIONS = setOf(StepAction.AIRPLANES_REMOVED, StepAction.SATELLITES_REMOVED, StepAction.STARS_PRESERVED, StepAction.NOTHING_ELSE_CHANGED)
        val VIDEO_EXTS = setOf("mov", "mp4", "m4v", "avi", "mkv", "mpg", "mpeg")
    }
}
