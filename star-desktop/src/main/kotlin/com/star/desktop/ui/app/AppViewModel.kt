package com.star.desktop.ui.app

import com.star.desktop.engine.DaemonProcess
import com.star.desktop.data.FrameRepository
import com.star.desktop.data.ImageCache
import com.star.desktop.data.LocalPreferences
import com.star.desktop.i18n.Strings
import com.star.desktop.i18n.localized
import com.star.desktop.data.OutlierRepository
import com.star.desktop.data.ProcessingRepository
import com.star.desktop.data.SessionRepository
import com.star.desktop.domain.CloseAction
import com.star.desktop.domain.CloseConfirmation
import com.star.desktop.domain.GpuToggle
import com.star.desktop.domain.InteractionMode
import com.star.desktop.domain.PendingWork
import com.star.desktop.domain.RecentFromOpen
import com.star.desktop.engine.EngineState
import com.star.desktop.domain.RenderState
import com.star.desktop.domain.RenderVideo
import com.star.desktop.domain.WarningRouting
import com.star.desktop.domain.WarningState
import com.star.desktop.domain.isRendering
import com.star.desktop.engine.EngineStatus
import com.star.desktop.ui.sequence.SequenceViewModel
import com.star.desktop.util.Log
import com.star.proto.CleanMethod
import com.star.proto.Config
import com.star.proto.OpenProgress
import com.star.proto.ProgressEvent
import com.star.proto.SequenceProgress
import com.star.proto.SessionInfo
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import com.star.desktop.domain.MenuBarOutcome
import com.star.desktop.domain.RunOutcome
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.withContext

/** A quit's wait for a close in progress: the engine gives a run 120 s to stop and the saves 120 s, and then some. */
private const val CLOSE_WAIT_MS = 250_000L
/** How long quitting waits for the engine to shut down before it goes without it. */
private const val QUIT_WAIT_MS = EngineState.SHUTDOWN_ANSWER_MS + DaemonProcess.KILL_GRACE_MS + DaemonProcess.FORCE_WAIT_MS

/** What the root window is showing. */
sealed interface AppScreen {
    data object Initial : AppScreen
    /** A wait with a title ([titleKey] is a catalogue key, so the title follows the language) and, if there is one, what it is on. */
    data class Loading(val titleKey: String, val detail: String?, val fraction: Float?) : AppScreen

    /** A source is being opened, with the Cancel that stops it (macOS `ImageSequenceLoadingView`). */
    data class Opening(val progress: com.star.desktop.domain.LoadingProgress) : AppScreen
    data class Sequence(val vm: SequenceViewModel) : AppScreen
}

/**
 * The new-source startup prompt flow (macOS `StartupView` / `StartupState`). Walked when a fresh
 * image sequence or video is opened: horizon? → camera moving? → (paint horizon yourself?) → what
 * to remove? Resuming a saved session (`OpenConfig`) skips it.
 *
 * `SELECT_HORIZON` is the static (single-horizon) variant; `SELECT_MOVING_HORIZONS` is the moving
 * variant where the user picks how many evenly-spaced frames to paint.
 */
enum class StartupStep { HORIZON, MOVING, SELECT_HORIZON, SELECT_MOVING_HORIZONS, REMOVAL }

/**
 * Evenly-spaced frame indices for [count] horizons over [total] frames (macOS
 * `ImageSequenceViewModel.calculateFrameIndices`): `count == 1` → `[0]`; `count >= total` → every
 * frame; otherwise `round(i * (total - 1) / (count - 1))` so the first is frame 0, the last is
 * `total - 1`, and the rest are spread evenly between.
 */
internal fun evenlySpacedFrameIndices(count: Int, total: Int): List<Int> {
    if (count <= 0 || total <= 0) return emptyList()
    if (count == 1) return listOf(0)
    if (count >= total) return (0 until total).toList()
    return (0 until count).map { i -> Math.round(i.toDouble() * (total - 1) / (count - 1)).toInt() }
}

/**
 * The frame a recorded horizon selection should resume on, or null when there is nothing to
 * resume (macOS `ImageSequenceViewModel.startupHorizonResumeFrame`).
 *
 * Null for a selection that was never started (empty list) or that ran to the end — the list is
 * cleared then, so a position past it means the two halves of the record disagree — and for a
 * frame the sequence does not have. That last one is not paranoia for its own sake: config.json
 * can be hand edited, and a sequence can be re-extracted at a different length while its config
 * survives.
 */
internal fun startupHorizonResumeFrame(indices: List<Int>, position: Int, frameCount: Int): Int? {
    if (position < 0 || position >= indices.size) return null
    val frameIndex = indices[position]
    if (frameIndex < 0 || frameIndex >= frameCount) return null
    return frameIndex
}

/**
 * How many reference horizons to suggest painting for a moving sequence of [total] frames (macOS
 * `ImageSequenceViewModel.suggestedMovingHorizonCount`). A moving camera drifts further over a
 * longer sequence, so `sqrt(total / 10)` tracks the length while growing slowly enough to stay
 * reasonable: 12 for the 1450 frame sequence 12 was measured to work well on, 14 at 2000, 22 at
 * 5000. The floor of 3 keeps the old fixed suggestion for anything under about 120 frames.
 */
internal fun suggestedMovingHorizonCount(total: Int): Int {
    if (total <= 0) return 1
    val scaled = Math.round(Math.sqrt(total.toDouble() / 10)).toInt()
    return minOf(maxOf(3, scaled), total)
}

/**
 * [suggestedMovingHorizonCount] bent by what the user picked last time, as recorded in
 * `LocalPreferences.movingHorizonCountMultiplier` (macOS `preferredMovingHorizonCount`). A null
 * multiplier — the user has never moved the stepper — leaves the suggestion alone.
 *
 * The baseline's floor of 3 deliberately does not apply here: a user who asked for fewer
 * references than star suggests gets fewer, down to one.
 */
internal fun preferredMovingHorizonCount(total: Int, multiplier: Double?): Int {
    val baseline = suggestedMovingHorizonCount(total)
    if (multiplier == null || multiplier <= 0 || !multiplier.isFinite()) return baseline
    val ceiling = maxOf(1, total)
    // compared as a Long before narrowing: a hand-edited multiplier can scale past Int range
    val scaled = Math.round(baseline * multiplier)
    if (scaled >= ceiling) return ceiling
    return maxOf(1, scaled.toInt())
}

/**
 * What to record when the user picks [chosen] horizons for a sequence of [total] frames: how their
 * choice compares to what star suggested for that length (macOS `movingHorizonCountMultiplier`).
 *
 * Deliberately unclamped — clamping would mean re-opening that same sequence offered a different
 * number than the one the user chose.
 */
internal fun movingHorizonCountMultiplier(chosen: Int, total: Int): Double =
    chosen.toDouble() / suggestedMovingHorizonCount(total)

/**
 * Where the startup flow goes after "was the camera moving?": straight to the removal question when the
 * sequence has no horizon, otherwise to choosing horizons, one for a static camera and several for a moving
 * one (macOS `MovingView`).
 */
internal fun stepAfterCameraMotion(hasHorizon: Boolean, moving: Boolean): StartupStep = when {
    !hasHorizon -> StartupStep.REMOVAL
    moving -> StartupStep.SELECT_MOVING_HORIZONS
    else -> StartupStep.SELECT_HORIZON
}

/**
 * Which question screen "Back" returns to from [step], derived from the answers already given rather than a
 * separate history stack, since they fully determine how [step] was reached (macOS
 * `RemovalView.previousStartupState`). null on the first screen.
 *
 * The answers are the session config's, whoever gave them: a session resumed part way through the startup flow
 * has them from the config too, which a private copy in the view model never had.
 */
internal fun previousStartupStep(step: StartupStep, hasHorizon: Boolean, moving: Boolean): StartupStep? = when (step) {
    StartupStep.HORIZON -> null
    StartupStep.MOVING -> StartupStep.HORIZON
    StartupStep.SELECT_HORIZON -> StartupStep.MOVING
    StartupStep.SELECT_MOVING_HORIZONS -> StartupStep.MOVING
    StartupStep.REMOVAL -> if (!hasHorizon) StartupStep.MOVING else if (moving) StartupStep.SELECT_MOVING_HORIZONS else StartupStep.SELECT_HORIZON
}

/**
 * [current] with what the removal question decides: the clean method (when one was chosen) and whether earth
 * alignment is allowed. Nothing else: whether there is a horizon and whether the camera moved were written
 * into the config as they were answered, and are the config's to say, not this call's to overwrite.
 */
internal fun withRemovalChoices(current: Config, cleanMethod: CleanMethod?, allowEarthAlignment: Boolean): Config {
    val b = current.toBuilder().setAllowEarthAlignment(allowEarthAlignment)
    cleanMethod?.let { b.setCleanMethod(it) }
    return b.build()
}

/**
 * The initial config for opening [source] (an image sequence's folder or a video file): StarCore's default clean
 * method (automatic), previews on, and output written into the folder that holds the source, never left to the daemon's
 * per-session scratch fallback (a fresh hidden temp dir on every open). Config's `basename` already embeds
 * the sequence's own dirname, so this can't collide with a sibling sequence, and opening the same source
 * again resolves to the same output location, which is what lets `FrameAirplaneRemover.init`'s
 * `outputFileExistsOnDisk()` check find a previous run's output and report finished frames as complete
 * instead of unprocessed (macOS `inputImageSequencePath`).
 *
 * With no remembered detection type the field stays absent, and the daemon then starts the sequence on StarCore's
 * default (Strong), as the Mac gui and the cli do.
 */
internal fun initialConfigBeside(source: String, detection: com.star.proto.DetectionType? = null, outputDir: String? = null): Config =
    SessionRepository.defaultInitialConfig().toBuilder()
        .setOutputPath(outputDir ?: java.io.File(source).parent ?: source)
        .also { b -> detection?.let { b.setDetectionType(it) } }
        .build()

/** The preference the macOS app stores under the same name: where "Load Video from URL…" last saved. */
private const val LAST_DOWNLOAD_FOLDER_KEY = "lastDownloadFolder"

/** The engine's error codes for an open another star's claim refuses, and for a cleanup refused before anything is deleted. */
private const val SEQUENCE_IN_USE = 423
private const val CLEANUP_REFUSED = 409

/**
 * Root app state (macOS `ViewModel`): owns the engine, repositories, prefs, and the current screen.
 * Engine status is collected in its own coroutine; opening a source routes Initial → Loading →
 * Sequence; engine death while a session is open surfaces an error and returns to Initial.
 */
class AppViewModel(
    private val scope: CoroutineScope,
    autoOpenPath: String? = null,
    private val autoMode: String? = null, // dev hook: "edit"/"scrub"/"grid" to land in a mode after auto-open
    private val autoFrame: Int? = null,   // dev hook: start at this frame index after auto-open
    /** Stands in for the engine's horizon submission packager and uploader, for tests. */
    horizonSubmissions: com.star.desktop.data.HorizonSubmissionRepository? = null,
    /** Carry on the uploads an earlier run did not finish, once the engine is up: the app does, a test does not touch the user's queue. */
    private val resumeHorizonUploads: Boolean = false,
    /** Whether there is a release newer than the version running (macOS checks GitHub at launch); replaced by tests. */
    private val releaseCheck: suspend (running: String) -> com.star.desktop.util.GitHubRelease? = { com.star.desktop.util.ReleaseCheck.check(it) },
    /** Stands in for the engine's help RPCs, for tests. */
    helpRepository: com.star.desktop.data.HelpRepository? = null,
    /** The engine; a test passes one that cannot start. */
    val engine: EngineState = EngineState(scope),
    /** Making the default reads and prunes the user's preferences file. */
    val prefs: LocalPreferences = LocalPreferences(),
) {

    /** The gate the horizon submission prompt is offered through, and the one-time question [StarApp] shows for it. */
    val horizonSubmissionQuestion = com.star.desktop.domain.HorizonSubmissionQuestion(prefs)

    private val horizonSubmissionRepo: com.star.desktop.data.HorizonSubmissionRepository =
        horizonSubmissions ?: com.star.desktop.data.EngineHorizonSubmissionRepository { engine.client }

    /** What has been saved from the painter, and the dialog offering to send it. */
    val horizonSubmission = com.star.desktop.domain.HorizonSubmissionFlow(horizonSubmissionQuestion)

    /** Horizon submissions being packaged and uploaded, in the app's scope: they outlive the sequence they came from. */
    val horizonUploads = com.star.desktop.domain.HorizonSubmissionUploads(scope, horizonSubmissionRepo)

    /** Whether the engine has anywhere to send a submission, as it last said. */
    private var horizonRelayConfigured = false

    /**
     * Note an explicit save of the painter's. The automatic line is what the engine kept from before the user's edit, else [firstFit];
     * nothing is recorded when there is nowhere to send a submission, or the engine cannot say.
     */
    suspend fun recordHorizonSave(svm: SequenceViewModel, frameIndex: Int, line: List<Int>, width: Int, height: Int, firstFit: List<Int>?) {
        val automatic = try {
            horizonSubmissionRepo.automatic(svm.sessionId, frameIndex, width, height)
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Throwable) {
            Log.w("Horizon") { "could not read the automatic horizon of frame $frameIndex: ${e.message}" }
            return
        }
        horizonRelayConfigured = automatic.canSubmit
        if (!automatic.canSubmit) return
        val compared = automatic.columns ?: firstFit
        val corrected = compared != null && com.star.desktop.domain.HorizonSubmissionPrompt.isCorrected(line, compared, height)
        horizonSubmission.record(com.star.desktop.domain.HorizonSave(frameIndex, corrected, line, width, height))
    }

    /** The painting is finished: offer to send what was corrected. Called while the painter's mode and frames are still the painting's. */
    fun offerHorizonSubmission(svm: SequenceViewModel, savedFrameIndex: Int) {
        val stationary = !startupCameraMoving
        horizonSubmission.offer(
            savedFrameIndex = savedFrameIndex,
            isStationary = stationary,
            startupIndices = if (svm.horizonPainterStartup.value) svm.startupHorizonIndices.value else null,
            relayConfigured = horizonRelayConfigured,
            makeDialog = { request ->
                com.star.desktop.domain.HorizonSubmissionDialogModel(
                    scope, request, stationary, svm.sessionId, horizonSubmissionRepo,
                    loadPicture = { index, thumbnail -> svm.loadThumb(index, thumbnail = thumbnail) },
                    loadLine = { index -> savedHorizonLine(svm, index) },
                )
            },
            send = { options, count -> horizonUploads.submit(svm.sessionId, options, count) },
            reopen = { request, shown -> backToHorizonPainting(svm, request, shown) },
        )
    }

    /** The reference saved on disk for [frameIndex], in image space; null when there is none or the engine cannot say. */
    private suspend fun savedHorizonLine(svm: SequenceViewModel, frameIndex: Int): com.star.desktop.domain.HorizonSave? {
        val reference = try {
            svm.horizon.getReference(svm.sessionId, frameIndex)
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Throwable) {
            Log.w("Horizon") { "could not read the horizon of frame $frameIndex: ${e.message}" }
            return null
        }
        if (!reference.exists) return null
        val columns = reference.columns
        return com.star.desktop.domain.HorizonSave(frameIndex, false, columns.horizonYList, columns.spaceWidth, columns.spaceHeight)
    }

    /** The dialog's "Back to painting": the painter again, on the frame the dialog shows, which loads what was saved there. */
    private fun backToHorizonPainting(svm: SequenceViewModel, request: com.star.desktop.domain.HorizonSubmissionRequest, frameIndex: Int) {
        if (currentSequence !== svm) return
        svm.backToHorizonPainting(frameIndex, request.startupIndices)
        request.startupIndices?.let { indices ->
            _startupStep.value = null
            scope.launch { recordStartupHorizonProgress(indices, svm.startupHorizonPosition.value) }
        }
    }

    init {
        // Before any window is composed, so the first frame the user sees is already in their
        // language rather than flashing English. Also before the engine connects, so the
        // locale sent on Daemon.Hello is the one the UI is actually showing.
        Strings.setOverride(prefs.language)
    }

    /** Every language the Language menu offers. */
    val availableLanguages get() = Strings.languages

    /** Switch languages, and remember it. `null` goes back to following the system. */
    fun setLanguage(code: String?) {
        prefs.setLanguage(code)
        Strings.setOverride(code)
        // The engine words its own warnings and errors: it is told, or they would stay in the language it started with.
        scope.launch { engine.announceLanguage() }
    }
    val imageCache = ImageCache()
    val sessions = SessionRepository { engine.client }

    // Stateless wrappers shared across sessions; ProcessingRepository is per-session (holds folded state).
    private val frameRepo = FrameRepository { engine.client }
    private val outlierRepo = OutlierRepository { engine.client }
    val alignmentRepo = com.star.desktop.data.AlignmentRepository { engine.client }
    val horizonRepo = com.star.desktop.data.HorizonRepository { engine.client }

    private var currentSequence: SequenceViewModel? = null

    /** A frame's picture from the open sequence (null until it exists, or with no sequence). */
    suspend fun framePicture(index: Int, mode: com.star.proto.FrameViewMode, thumbnail: Boolean = false): androidx.compose.ui.graphics.ImageBitmap? =
        currentSequence?.loadThumb(index, mode, thumbnail)

    /** The open sequence's session, null without one. */
    val openSessionId: String? get() = currentSequence?.sessionId

    /** How many runs the open sequence has started, and whether one is going now (for the Gherkin runner). */
    val openRunsStarted: Int get() = currentSequence?.runsStarted ?: 0
    val openShowsProcessingModal: Boolean? get() = currentSequence?.showProcessingModal?.value
    val openIsProcessing: Boolean get() = currentSequence?.isProcessing?.value == true

    /** The open sequence's current frame index; 0 without one. */
    val currentFrameIndex: Int get() = currentSequence?.currentIndex?.value ?: 0

    /** What this class itself runs for the open session (the render-prompt and error collectors); cancelled when it closes. */
    private var sessionScope: CoroutineScope? = null

    val engineStatus: StateFlow<EngineStatus> = engine.status

    private val _screen = MutableStateFlow<AppScreen>(AppScreen.Initial)
    val screen: StateFlow<AppScreen> = _screen.asStateFlow()

    private val _error = MutableStateFlow<String?>(null)
    val error: StateFlow<String?> = _error.asStateFlow()

    // Crash recovery: when the engine dies mid-session we offer Restart (re-opens via OpenConfig).
    private val _engineDown = MutableStateFlow<String?>(null)
    val engineDown: StateFlow<String?> = _engineDown.asStateFlow()
    private var lastResumePath: String? = null   // config.json of the open session, for re-open after restart

    private val _recentFiles = MutableStateFlow(prefs.recentFiles)
    val recentFiles: StateFlow<List<String>> = _recentFiles.asStateFlow()

    val export = com.star.desktop.data.ExportRepository { engine.client }

    /**
     * Apply [config] to the open session (`Sequence.UpdateConfig`), and tell what is showing if the clean method
     * changed, so frames loaded earlier do not keep reporting the old one and the tool is reset if the new method
     * has none. Throws if the daemon refuses it.
     */
    suspend fun updateSessionConfig(config: Config): Config {
        val beforeConfig = sessions.session.value?.config
        val before = beforeConfig?.cleanMethod
        val beforeDetection = beforeConfig?.detectionType
        val updated = sessions.updateConfig(config)
        // The GPU toggles are about this machine, not this sequence: what the user changed is what every sequence opened from now on starts with.
        if (beforeConfig != null) GpuToggle.changed(beforeConfig, updated).forEach { (toggle, value) -> prefs.setGpu(toggle, value) }
        if (before != null && updated.cleanMethod != before) currentSequence?.cleanMethodChanged(updated.cleanMethod)
        // The type the user picks is the one the next sequence starts from, wherever it was picked (macOS keeps it as it changes).
        if (beforeDetection != null && updated.detectionType != beforeDetection) rememberDetectionType(updated.detectionType)
        return updated
    }

    /**
     * The detection-type picker beside "re-process the next N frames" (macOS RightPanel): applied to the session, and kept as the user's
     * choice for the next one under the key the macOS app uses (`processingType`, the type's name).
     */
    fun setDetectionType(type: com.star.proto.DetectionType) {
        val written = configEdits.edit { if (it.detectionType != type) it.toBuilder().setDetectionType(type).build() else null }
        scope.launch {
            written.join()
            rememberDetectionType(type)
        }
    }

    /** The detection type new sequences start from: the one the user last chose (macOS `userPreferences.processingType`), if they have. */
    fun savedDetectionType(): com.star.proto.DetectionType? = com.star.desktop.domain.DetectionPreference.fromPref(prefs.string(com.star.desktop.domain.DetectionPreference.KEY))

    /** Keep [type] as the user's choice for the next sequence, under the key the macOS app uses. */
    fun rememberDetectionType(type: com.star.proto.DetectionType) {
        prefs.setString(com.star.desktop.domain.DetectionPreference.KEY, com.star.desktop.domain.DetectionPreference.toPref(type))
    }

    /**
     * "Use of this Mac" (macOS ResourceProfileView): how much of the machine a run may take, `full`, `balanced`, `light` or `custom`. Applied to
     * the session at once, which reaches a run in progress (the daemon moves its limits then and there).
     */
    fun setResourceProfile(profile: String) {
        configEdits.edit {
            if (it.hasResourceProfile() && it.resourceProfile == profile) null
            else com.star.desktop.domain.ResourceProfiles.switchTo(it, profile)
        }
    }

    /** The Custom limits, set as the popover edits them (macOS applies each as it changes, and a run in progress moves to it). */
    fun setCustomLimits(limits: com.star.desktop.domain.CustomLimits) {
        configEdits.edit { limits.applyTo(it) }
    }

    // The Custom limits popover (macOS `ResourceCustomLimitsView`): up while the user is editing them.
    private val _showCustomLimits = MutableStateFlow(false)
    val showCustomLimits: StateFlow<Boolean> = _showCustomLimits.asStateFlow()
    fun openCustomLimits() { _showCustomLimits.value = true }
    fun closeCustomLimits() { _showCustomLimits.value = false }

    /**
     * What applying [config] would do to the work already on disk (the settings sheet's red line, and Process Now becoming Update); null when
     * the daemon could not say, which the sheet reads as nothing to warn about.
     */
    suspend fun previewConfigChange(config: Config): com.star.proto.ConfigChangePreview? =
        runCatching { sessions.previewConfigChange(config) }.getOrNull()

    /**
     * The answer to "re-process the already processed frames with these settings?": apply [config] with [reprocess] set as the answer, which
     * decides whether a change throws away what it invalidated and builds it again, or keeps it and applies only to the frames still to do. A
     * run that is going is restarted so that the change reaches the frames it has not got to (its graph was planned under the old settings);
     * otherwise processing starts, with the usual question about rendering after.
     */
    fun updateSettingsAndProcess(config: Config, reprocess: Boolean) {
        scope.launch {
            val running = currentSequence?.isProcessing?.value == true
            applySettingsThenProcess(
                update = { updateSessionConfig(config.toBuilder().setReprocessOnSettingsChange(reprocess).build()) },
                report = { report(it.message ?: it.toString()) },
                close = { closeSettings() },
                process = {
            if (running) {
                // As the gui: stop, and ask the question about rendering again, since the answer given was for the run being replaced (P4).
                // With the question turned off there is nothing to ask, and the run is started over in one step.
                if (prefs.skipRenderPromptAfterProcessing) {
                    renderQuestion.disarm()
                    currentSequence?.restartProcessing()
                } else {
                    currentSequence?.cancelProcessing()
                    requestProcessAll()
                }
            } else {
                requestProcessAll()
            }
                },
            )
        }
    }

    // The Preferences dialog (macOS's sheet on Cmd-,); the Processing Settings it used to open are Cmd-Shift-,.
    private val _showPreferences = MutableStateFlow(false)
    val showPreferences: StateFlow<Boolean> = _showPreferences.asStateFlow()
    fun openPreferences() { _showPreferences.value = true }
    fun closePreferences() { _showPreferences.value = false }

    private val _showSettings = MutableStateFlow(false)
    val showSettings: StateFlow<Boolean> = _showSettings.asStateFlow()
    fun openSettings() { _showSettings.value = true }
    fun closeSettings() { _showSettings.value = false }

    private val _showRenderVideo = MutableStateFlow(false)
    val showRenderVideo: StateFlow<Boolean> = _showRenderVideo.asStateFlow()
    private val _renderVideoAutoStart = MutableStateFlow(false)
    val renderVideoAutoStart: StateFlow<Boolean> = _renderVideoAutoStart.asStateFlow()
    /**
     * How the automatic render is to be done, as chosen in the pre-processing prompt's options step: the dialog starts from it and not from the
     * config. null for every other render. Held from the end of the run to the render's start, or the dialog's closing.
     */
    var pendingRenderSettings: com.star.proto.VideoEncodeSettings? = null
        private set
    fun openRenderVideo(autoStart: Boolean = false, settings: com.star.proto.VideoEncodeSettings? = null) {
        pendingRenderSettings = settings
        _renderVideoAutoStart.value = autoStart
        _showRenderVideo.value = true
    }
    fun closeRenderVideo(revealAfter: String? = null) {
        // The dialog is the only way to stop a render: closing it over one would leave ffmpeg writing a video nobody is looking at.
        if (isRendering) return
        // After a Delete the session is closed under the dialog: closing the dialog closes the sequence too, and the start screen shows
        // with no panel. The reveal comes after that, so the file manager is what ends up in front.
        val deleted = _cleanedUpAfterRender.value
        _cleanedUpAfterRender.value = false
        if (deleted) {
            val closed = unloadSession()
            if (revealAfter != null) scope.launch {
                closed.join()
                revealVideo(revealAfter)
            }
        }
        _showRenderVideo.value = false
        _renderVideoAutoStart.value = false
        pendingRenderSettings = null
        _renderState.value = RenderState.Choosing
    }

    // ---- the render itself (macOS RenderVideoSheetView's isRendering / renderSuccess / renderingError) ----
    //
    // Held here and not in the dialog so that anything that has to know whether a render is going can ask: closing the window will.
    private val _renderState = MutableStateFlow<RenderState>(RenderState.Choosing)

    // How the last run ended, for the tray icon: cleared when the tray is clicked or a run starts (macOS `ViewModel.menuBarOutcome`).
    private val _menuBarOutcome = MutableStateFlow(MenuBarOutcome())
    val menuBarOutcome: StateFlow<MenuBarOutcome> = _menuBarOutcome.asStateFlow()
    private fun startRun() = _menuBarOutcome.update { it.runStarted() }
    private fun endRun(outcome: RunOutcome) = _menuBarOutcome.update { it.runEnded(outcome) }
    fun menuOpened() = _menuBarOutcome.update { it.menuOpened() }
    val renderState: StateFlow<RenderState> = _renderState.asStateFlow()
    private var renderJob: Job? = null

    /** Whether a video is being rendered. */
    val isRendering: Boolean get() = _renderState.value.isRendering

    /**
     * Render the video with [settings] into [fileName] (which only says what to call it in the dialog: the daemon names the file and says where it
     * put it). Ends in [RenderState.Succeeded] with where it went, or [RenderState.Failed]; cancelling ([cancelRender]) closes the dialog (as the
     * macOS sheet does), with the daemon having stopped ffmpeg and removed the partial file.
     */
    fun startRender(settings: com.star.proto.VideoEncodeSettings, fileName: String) {
        val sessionId = sessions.sessionId ?: return
        if (isRendering) return
        // Said once, here: the dialog is not asked to start again by the render prompt's "Yes" after this.
        consumeRenderVideoAutoStart()
        pendingRenderSettings = null
        writeToConfig { RenderAnswer.rendering(it, settings) } // kept with the sequence
        _renderState.value = RenderState.Rendering(fileName, 0, 0)
        startRun()
        renderJob = scope.launch {
            try {
                var writtenTo: String? = null
                var missing = 0
                var total = 0
                export.exportVideo(sessionId, "", settings).collect { ev ->
                    when (ev.kindCase) {
                        ProgressEvent.KindCase.IO_PROGRESS ->
                            _renderState.value = RenderState.Rendering(fileName, ev.ioProgress.current, ev.ioProgress.total, ev.ioProgress.savingEdits)
                        ProgressEvent.KindCase.VIDEO_EXPORTED -> {
                            writtenTo = ev.videoExported.outputVideoPath
                            missing = ev.videoExported.missingFrames
                            total = ev.videoExported.totalFrames
                        }
                        else -> Unit
                    }
                }
                val path = writtenTo?.takeIf { it.isNotEmpty() }
                _renderState.value = RenderState.Succeeded(path?.let { RenderVideo.fileName(it) } ?: fileName, path, missing, total)
                endRun(RunOutcome.FINISHED)
                offerCleanup(path, missing)
            } catch (e: CancellationException) {
                // The user stopped it: put the dialog away, as the macOS sheet does, and not back at the choices. The state is no longer
                // Rendering, so the close goes through.
                _renderState.value = RenderState.Choosing
                closeRenderVideo()
                throw e
            } catch (e: Throwable) {
                Log.w("App") { "render failed: ${e.message}" }
                _renderState.value = RenderState.Failed(e.message ?: e.toString())
                endRun(RunOutcome.FAILED)
            } finally {
                renderJob = null
            }
        }
    }

    /** Stop the render in progress. */
    fun cancelRender() { renderJob?.cancel() }

    // ---- "Delete the intermediate files?" after a render (macOS `CleanupPrompt`) ----
    private val _cleanupPrompt = MutableStateFlow<com.star.desktop.domain.CleanupPrompt?>(null)

    /** The question that follows a render that wrote its video, with what deleting would free; null when none is up. */
    val cleanupPrompt: StateFlow<com.star.desktop.domain.CleanupPrompt?> = _cleanupPrompt.asStateFlow()

    /**
     * Ask what deleting would free and put the question up, unless "Don't ask again" was ticked, there is nothing to free, or the video left
     * frames out. A failed estimate asks nothing.
     */
    private fun offerCleanup(videoPath: String?, missingFrames: Int) {
        if (videoPath.isNullOrEmpty() || !com.star.desktop.domain.CleanupPrompt.mayFollow(missingFrames, prefs.skipCleanupPromptAfterRender)) return
        scope.launch {
            runCatching { sessions.cleanupEstimate(videoPath) }
                .onSuccess { estimate ->
                    if (com.star.desktop.domain.CleanupPrompt.shouldAsk(prefs.skipCleanupPromptAfterRender, estimate)) {
                        _cleanupPrompt.value = com.star.desktop.domain.CleanupPrompt.of(videoPath, estimate)
                    }
                }
                .onFailure { Log.w("App") { "could not estimate the intermediate files: ${it.message}" } }
        }
    }

    /** True for the length of the delete: the render dialog says it is deleting, with no buttons. */
    private val _cleanupInProgress = MutableStateFlow(false)
    val cleanupInProgress: StateFlow<Boolean> = _cleanupInProgress.asStateFlow()

    /** A Delete finished (even with an error): the session is closed on the daemon, and closing the render dialog closes the sequence here. */
    private val _cleanedUpAfterRender = MutableStateFlow(false)
    val cleanedUpAfterRender: StateFlow<Boolean> = _cleanedUpAfterRender.asStateFlow()

    /** Shows [path] in the file manager; the failure is the caller's to say. */
    suspend fun revealVideo(path: String): Boolean = withContext(Dispatchers.IO) { com.star.desktop.util.FileReveal.reveal(java.io.File(path)) }

    /** The prompt's Keep. */
    fun keepIntermediateData(dontAskAgain: Boolean = false) {
        if (dontAskAgain) prefs.setSkipCleanupPrompt(true)
        _cleanupPrompt.value = null
    }

    /**
     * The prompt's Delete: the daemon closes the session and deletes what the cli's plan names (`RunCleanup`), keeping config.json, the source
     * video and the rendered video, and marks the config. The render dialog says it is deleting, then shows "Successfully Rendered" again;
     * closing it ([closeRenderVideo]) closes the sequence, with no cleaned-up panel.
     */
    fun deleteIntermediateData(dontAskAgain: Boolean = false) {
        val prompt = _cleanupPrompt.value ?: return
        if (dontAskAgain) prefs.setSkipCleanupPrompt(true)
        _cleanupPrompt.value = null
        _cleanupInProgress.value = true
        scope.launch {
            val outcome = try { runCatching { sessions.cleanupRun(prompt.videoPath) } } finally { _cleanupInProgress.value = false }
            // refused (another star has the sequence, or a video is still being written): nothing was deleted and the session stays
            val refusal = outcome.exceptionOrNull() as? com.star.desktop.engine.StarRpcException
            if (refusal?.code == CLEANUP_REFUSED) {
                _error.value = refusal.detail
                return@launch
            }
            _cleanedUpAfterRender.value = true
            outcome
                .onSuccess { if (it.error.isNotEmpty()) _error.value = localized("ui.intermediate_files_delete_failed", it.error) }
                .onFailure { _error.value = localized("ui.intermediate_files_delete_failed", it.message ?: it.toString()) }
        }
    }

    // ---- a sequence whose frames were deleted after rendering ----
    private val _cleanedUp = MutableStateFlow<com.star.desktop.domain.CleanedUpSequence?>(null)

    /** The panel that says the frames were deleted, over the start screen, in place of opening a sequence that cannot be opened; null when none is up. */
    val cleanedUp: StateFlow<com.star.desktop.domain.CleanedUpSequence?> = _cleanedUp.asStateFlow()

    private suspend fun showCleanedUpPanel(configPath: String, request: Long): Boolean {
        val inspect = runCatching { sessions.inspectConfig(configPath) }.getOrNull() ?: return false
        if (request != openRequest) return false
        val cleaned = com.star.desktop.domain.CleanedUpSequence.of(configPath, inspect) ?: return false
        // what was open is replaced by this, as an open would
        lifecycle.cancelOpen()
        unloadSession()
        _cleanedUp.value = cleaned
        return true
    }

    fun closeCleanedUp() { _cleanedUp.value = null }

    /** The panel's Reveal Video: the video the frames were extracted from. */
    fun revealCleanedUpVideo() {
        val video = _cleanedUp.value?.sourceVideoPath ?: return
        scope.launch { withContext(Dispatchers.IO) { com.star.desktop.util.FileReveal.reveal(java.io.File(video)) } }
    }

    /** The panel's Import Video Again: the import dialog for the video the frames came from, as File > Open Video would. */
    fun reimportCleanedUpVideo() {
        val cleaned = _cleanedUp.value ?: return
        val video = cleaned.sourceVideoPath?.takeIf { cleaned.canImportAgain } ?: return
        _cleanedUp.value = null
        openVideo(video)
    }

    /** The render the prompt asked for has started: the dialog must not start another when something it watches changes. */
    fun consumeRenderVideoAutoStart() { _renderVideoAutoStart.value = false }

    // ---- process → render prompt flow (macOS Pre/PostProcessingRenderPrompt) ----
    private val _showPreRenderPrompt = MutableStateFlow(false)
    val showPreRenderPrompt: StateFlow<Boolean> = _showPreRenderPrompt.asStateFlow()
    /** Which step of the pre-processing prompt is up: the question, or the render options after Yes. */
    private val preRenderFlow = PreRenderPromptFlow()
    /** [PreRenderPromptFlow.Step.CHOOSING] while the render options are up in place of the question. */
    val preRenderStep: StateFlow<PreRenderPromptFlow.Step> = preRenderFlow.step
    private val _showPostRenderPrompt = MutableStateFlow(false)
    val showPostRenderPrompt: StateFlow<Boolean> = _showPostRenderPrompt.asStateFlow()
    /** The question at the end of a run, and which run it is about (P11). */
    private val renderQuestion = RenderQuestion()

    /** Arm the end-of-run question for the run the next `processAll` (or resume) starts. */
    private fun armRenderQuestion(render: Boolean, ask: Boolean, settings: com.star.proto.VideoEncodeSettings? = null) {
        renderQuestion.arm(forRun = (currentSequence?.runsStarted ?: 0) + 1, render = render, ask = ask, settings = settings)
    }

    /** Entry point for "Process All": skip-pref → start directly; otherwise show the pre-render prompt. */
    fun requestProcessAll() {
        val svm = currentSequence ?: return
        if (prefs.skipRenderPromptAfterProcessing) {
            renderQuestion.disarm()
            svm.processAll()
        } else {
            preRenderFlow.open()
            _showPreRenderPrompt.value = true
        }
    }

    /** [settings]: how to render at the end of the run when [autoRender], as chosen in the options step; null renders from the config. */
    fun confirmStartProcessing(autoRender: Boolean, dontAskAgain: Boolean, settings: com.star.proto.VideoEncodeSettings? = null) {
        if (dontAskAgain) prefs.setSkipRenderPrompt(true)
        armRenderQuestion(render = autoRender, ask = !dontAskAgain, settings = settings)
        preRenderFlow.reset()
        _showPreRenderPrompt.value = false
        // Kept with the sequence, so that resuming it need not ask again. The run starts once it is written, and takes the config as it is.
        val sequence = currentSequence ?: return
        val written = writeToConfig { RenderAnswer.answered(it, autoRender, settings) }
        scope.launch {
            val started = configEdits.startIfStored(written) { if (currentSequence === sequence) sequence.processAll() }
            if (!started) renderQuestion.disarm() // armed for a run that is not happening
        }
    }

    /** The prompt's Yes: the render options come next, and nothing starts yet. */
    fun chooseRenderOptions() { preRenderFlow.yes() }

    /** Cancel in the render options: back to the question, with nothing started. */
    fun cancelRenderOptions() { preRenderFlow.cancelOptions() }

    /** "Use These Settings": process, and render with [settings] when it is done. */
    fun confirmRenderOptions(settings: com.star.proto.VideoEncodeSettings) {
        val start = preRenderFlow.confirm(settings) ?: return
        confirmStartProcessing(start.autoRender, start.dontAskAgain, start.settings)
    }

    fun dismissPostRenderPrompt() { _showPostRenderPrompt.value = false }

    /** Post-prompt "Preview first": play the final frames from the start. */
    fun previewFinalFrames() {
        _showPostRenderPrompt.value = false
        currentSequence?.let {
            it.setViewMode(com.star.proto.FrameViewMode.VIEW_PROCESSED)
            it.goToFirst()
            it.startPlaybackForward() // from the start, forward, and not toggled off if it was already playing
        }
    }

    fun confirmRenderAfterProcessing() {
        _showPostRenderPrompt.value = false
        openRenderVideo(autoStart = true)
    }

    private fun handleProcessingDone() {
        val settings = renderQuestion.renderSettings   // done() drops them
        when (renderQuestion.done(currentSequence?.runsStarted ?: 0)) {
            RenderQuestion.Outcome.RENDER -> openRenderVideo(autoStart = true, settings = settings)
            RenderQuestion.Outcome.ASK -> _showPostRenderPrompt.value = true
            RenderQuestion.Outcome.NOTHING -> Unit
        }
    }

    private val _showOutlierWindow = MutableStateFlow(false)
    val showOutlierWindow: StateFlow<Boolean> = _showOutlierWindow.asStateFlow()
    fun toggleOutlierWindow() {
        if (!_showOutlierWindow.value && !workingFilesAvailable(com.star.desktop.domain.WorkingFilesFeature.OUTLIER_WINDOW)) return
        _showOutlierWindow.value = !_showOutlierWindow.value
    }

    /** Whether [feature] can run on the open sequence: not when the working files it reads were deleted after a render (and not yet made again). */
    fun workingFilesAvailable(feature: com.star.desktop.domain.WorkingFilesFeature): Boolean =
        feature.isAvailable(currentSequence?.workingFilesGone?.value == true)
    fun closeOutlierWindow() { _showOutlierWindow.value = false }

    private val _showAlignmentWindow = MutableStateFlow(false)
    val showAlignmentWindow: StateFlow<Boolean> = _showAlignmentWindow.asStateFlow()
    fun toggleAlignmentWindow() {
        if (!_showAlignmentWindow.value && !workingFilesAvailable(com.star.desktop.domain.WorkingFilesFeature.ALIGNMENT_WINDOW)) return
        _showAlignmentWindow.value = !_showAlignmentWindow.value
    }
    fun openAlignmentWindow() {
        if (workingFilesAvailable(com.star.desktop.domain.WorkingFilesFeature.ALIGNMENT_WINDOW)) _showAlignmentWindow.value = true
    }
    fun closeAlignmentWindow() { _showAlignmentWindow.value = false }

    /** Keeps the machine from sleeping while work is running; a replacement can be given for a test. */
    internal var sleepInhibitor: com.star.desktop.util.SleepBlocker = com.star.desktop.util.SleepInhibitor()

    private val _showBlobWindow = MutableStateFlow(false)
    val showBlobWindow: StateFlow<Boolean> = _showBlobWindow.asStateFlow()
    fun toggleBlobWindow() { _showBlobWindow.value = !_showBlobWindow.value }
    fun closeBlobWindow() { _showBlobWindow.value = false }

    /** The Blob Processing window's steps, from the engine. */
    val blobProcessing = com.star.desktop.ui.windows.BlobProcessingModel(scope, com.star.desktop.data.BlobRepository { engine.client })

    private val _showDebugWindow = MutableStateFlow(false)
    val showDebugWindow: StateFlow<Boolean> = _showDebugWindow.asStateFlow()
    fun toggleDebugWindow() { _showDebugWindow.value = !_showDebugWindow.value }
    fun closeDebugWindow() { _showDebugWindow.value = false }

    /** The Debug window's choices: the log's level, and the files it is written to. */
    val debugLog = DebugLogSettings(
        scope,
        tellEngine = { level, fileEnabled, fileLevel ->
            try {
                engine.client?.setLogLevel(level, fileEnabled, fileLevel)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                com.star.desktop.util.Log.w("App") { "could not tell the engine its log level: ${e.message}" }
                null
            }
        },
        logsDirectory = { java.io.File(engine.engineLogPath).parentFile },
    )

    /** Where the engine's log (everything it writes to stderr) is kept. */
    val engineLogPath: String get() = engine.engineLogPath

    private val _showInfoDialog = MutableStateFlow(false)
    val showInfoDialog: StateFlow<Boolean> = _showInfoDialog.asStateFlow()
    fun openInfoDialog() { _showInfoDialog.value = true }
    fun closeInfoDialog() { _showInfoDialog.value = false }

    // Which tab of the Info dialog was last open, kept for the app's life (macOS `ViewModel.currentInfoType`), not for each time it opens.
    // ---- "Get help with a problem" (macOS HelpRequestView), from any screen ----
    private val helpRepo: com.star.desktop.data.HelpRepository = helpRepository ?: com.star.desktop.data.EngineHelpRepository { engine.client }
    private val _helpDialog = MutableStateFlow<com.star.desktop.domain.HelpRequestModel?>(null)
    val helpDialog: StateFlow<com.star.desktop.domain.HelpRequestModel?> = _helpDialog.asStateFlow()
    fun openHelpDialog() {
        if (_helpDialog.value != null) return
        _helpDialog.value = com.star.desktop.domain.HelpRequestModel(
            scope, helpRepo, com.star.desktop.domain.HelpRequestModel.extraFor(runningVersion), onClose = { _helpDialog.value = null },
        )
    }

    private val _currentInfoType = MutableStateFlow(com.star.desktop.ui.dialogs.InfoType.ABOUT)
    val currentInfoType: StateFlow<com.star.desktop.ui.dialogs.InfoType> = _currentInfoType.asStateFlow()
    fun setInfoType(type: com.star.desktop.ui.dialogs.InfoType) { _currentInfoType.value = type }

    // §4.4: non-blocking warning when a resumed session's config.starVersion ≠ the running engine.
    private val _versionWarning = MutableStateFlow<String?>(null)
    val versionWarning: StateFlow<String?> = _versionWarning.asStateFlow()
    fun dismissVersionWarning() { _versionWarning.value = null }

    // ---- a new release (macOS NewReleaseSheetView) ----
    private val _newRelease = MutableStateFlow<com.star.desktop.util.GitHubRelease?>(null)

    /** A release newer than the one running, to tell the user about on the start screen; null when there is none or it was put off. */
    val newRelease: StateFlow<com.star.desktop.util.GitHubRelease?> = _newRelease.asStateFlow()

    /** The version of the engine, which is the version of Star running (they are one release). */
    val runningVersion: String? get() = (engine.status.value as? EngineStatus.Connected)?.daemonVersion

    /** "Upgrade Later". */
    fun dismissNewRelease() { _newRelease.value = null }

    // ---- engine warnings pushed by the daemon ----
    //
    // Memory pressure, output it could not write, a disk with no room. Before the daemon could
    // push these they went only to its stderr, which this client drains into a sink that in a
    // packaged app goes nowhere a user can read — so a run walking into an out-of-memory kill
    // looked completely normal right up until the engine died.
    //
    // Routed as the Mac app does (see WarningRouting): a critical one interrupts once per kind; everything else is a banner, which comes down by
    // itself after a minute when it is about a state that passes and stays until dismissed otherwise.
    private val _warningState = MutableStateFlow(WarningState())
    val warningState: StateFlow<WarningState> = _warningState.asStateFlow()
    private var bannerExpiry: Job? = null

    /** A warning from the engine. */
    fun report(warning: com.star.proto.Warning) {
        // A run that died in a GPU merge: GPU merge is off from here on, for sessions opened later too.
        com.star.desktop.domain.GpuMergeTurnedOff.apply(warning, prefs)
        _warningState.update { WarningRouting.report(it, warning, System.currentTimeMillis()) }
        val banner = _warningState.value.banner
        // The newest report wins, so whatever timer was running was for one that is gone.
        bannerExpiry?.cancel()
        bannerExpiry = null
        if (banner != null && banner.warning === warning) {
            WarningRouting.lifetimeMs(warning)?.let { lifetime ->
                bannerExpiry = scope.launch {
                    delay(lifetime)
                    _warningState.update { WarningRouting.expire(it, banner) }
                }
            }
        }
    }

    fun dismissBanner() {
        bannerExpiry?.cancel()
        bannerExpiry = null
        _warningState.update { WarningRouting.dismissBanner(it) }
    }

    /** The critical warning's OK. */
    fun acknowledgeWarning() { _warningState.update { WarningRouting.acknowledge(it) } }

    // ---- new-source startup prompts (macOS StartupView) ----
    private val _startupStep = MutableStateFlow<StartupStep?>(null) // null = not showing
    val startupStep: StateFlow<StartupStep?> = _startupStep.asStateFlow()
    // The answers are not kept here: each is written into the session config as it is given (macOS does the
    // same through the view model's didSet), so the config is the one record of them, a resumed session has
    // them from the start, and closing the prompts or opening Advanced cannot lose or overwrite them.
    private val startupHasHorizon: Boolean get() = sessions.session.value?.config?.horizonDetectionEnabled ?: false
    private val startupCameraMoving: Boolean get() = sessions.session.value?.config?.tripodHeadWasMoving ?: false

    /** Every single-setting change to the session config goes through here: see [ConfigEdits]. */
    private val configEdits = ConfigEdits(
        scope, read = { sessions.getConfig() }, write = { updateSessionConfig(it) }, report = { report(it) },
    )

    /** The last "Speed vs. Sharpness" write and render-video tick that nothing has started processing on since. */
    private var divisorWrite: Deferred<String?>? = null
    private var renderTickWrite: Deferred<String?>? = null

    /** Write one answer (a startup prompt's, or the render prompt's) into the session config, after any still being written. */
    private fun writeToConfig(change: (Config.Builder) -> Unit): Deferred<String?> =
        configEdits.edit { it.toBuilder().also(change).build() }

    /**
     * Whether this machine can detect on the open sequence at full resolution (the "Speed vs. Sharpness" advice on the removal prompt), or
     * null when the daemon could not say. Asked fresh each time: it depends on settings that move it, such as use of this Mac.
     */
    suspend fun keypointAdvice(): com.star.proto.KeypointDivisorAdvice? =
        runCatching { sessions.getKeypointAdvice() }
            .onFailure { Log.w("App") { "could not get the keypoint divisor advice: ${it.message}" } }
            .getOrNull()

    /**
     * The "Speed vs. Sharpness" value, written into the session config as it is typed or picked (macOS does the same through the view
     * model's didSet): Start Processing is right beside the field, and a value held back until "commit" would be lost to the click on it.
     * Sending it is also what marks it chosen, so the daemon's automatic default does not pick another over it.
     */
    fun setKeypointDivisor(divisor: Double) {
        divisorWrite = writeToConfig { it.setAlignmentKeypointDetectionDivisor(divisor) }
    }

    /** Prompt 1 answer: does the sequence include a horizon? */
    fun startupAnswerHorizon(hasHorizon: Boolean) {
        val written = writeToConfig { it.setHorizonDetectionEnabled(hasHorizon) }
        // An answer that was not stored leaves the question up, so nothing is processed with the old one.
        scope.launch { if (written.await() == null) _startupStep.value = StartupStep.MOVING }
    }

    /** Prompt 2 answer: was the camera moving (false = static on a tripod)? */
    fun startupAnswerMoving(moving: Boolean) {
        val written = writeToConfig { it.setTripodHeadWasMoving(moving) }
        scope.launch {
            if (written.await() == null) _startupStep.value = stepAfterCameraMotion(startupHasHorizon, moving)
        }
    }

    /**
     * Prompt 3 (static) answer: paint the horizon yourself? Yes → open the painter on the current
     * frame in startup mode (single horizon); No → removal. (macOS `SelectHorizonView`.)
     */
    fun startupAnswerSelectHorizon(selectYourself: Boolean) {
        if (selectYourself) startStaticHorizonStartupFlow()
        else _startupStep.value = StartupStep.REMOVAL
    }

    /**
     * Prompt 3 (moving) "Yes, select N horizons": open the painter in startup mode and step through
     * [count] evenly-spaced frames (macOS `startMovingHorizonStartupFlow`). "No" goes to removal via
     * [startupAnswerSelectHorizon].
     */
    fun startMovingHorizonStartupFlow(count: Int) {
        val svm = currentSequence ?: return
        horizonSubmission.clear()
        scope.launch {
            configEdits.latest?.join() // the answers that led here are in the config before references are saved against it
            val indices = evenlySpacedFrameIndices(count, svm.frameCount)
            svm.beginStartupHorizon(indices)
            recordStartupHorizonProgress(indices, 0)
            _startupStep.value = null
        }
    }

    /** Static SelectHorizon "Yes": paint the single current frame in startup mode. */
    private fun startStaticHorizonStartupFlow() {
        val svm = currentSequence ?: return
        horizonSubmission.clear()
        scope.launch {
            configEdits.latest?.join()
            // A one-frame list rather than the empty one this used to pass, so an interrupted
            // static selection resumes by the same route as a moving one. See
            // SequenceViewModel.beginStartupHorizon for why nothing downstream notices.
            val indices = listOf(svm.currentIndex.value)
            svm.beginStartupHorizon(indices)
            recordStartupHorizonProgress(indices, 0)
            _startupStep.value = null
        }
    }

    /** Painter "Next"/"Continue" in startup mode: advance to the next frame, or finish → removal. */
    fun startupHorizonAdvanceOrContinue() {
        val svm = currentSequence ?: return
        if (svm.startupHorizonHasMore()) {
            svm.advanceStartupHorizon()
            scope.launch {
                recordStartupHorizonProgress(svm.startupHorizonIndices.value,
                                             svm.startupHorizonPosition.value)
            }
        } else {
            offerHorizonSubmission(svm, svm.currentIndex.value)
            continueToRemovalFromHorizonPainter()
        }
    }

    /** Finish startup horizon painting → show the removal prompt (macOS `continueToRemovalFromHorizonPainter`). */
    fun continueToRemovalFromHorizonPainter() {
        currentSequence?.endStartupHorizon()
        scope.launch { recordStartupHorizonProgress(emptyList(), 0) } // finished: nothing to resume
        _startupStep.value = StartupStep.REMOVAL
    }

    /** Painter "Cancel" in startup mode → back to the moving/stationary question (macOS `returnToMovingViewFromHorizonPainter`). */
    fun cancelStartupHorizon() {
        horizonSubmission.clear()
        currentSequence?.endStartupHorizon()
        scope.launch { recordStartupHorizonProgress(emptyList(), 0) } // backed out: nothing to resume
        _startupStep.value = StartupStep.MOVING
    }

    /**
     * Mirror the painter's position in the startup horizon flow into the session config, so a
     * selection the user is part way through survives the session.
     *
     * Written on every step, not once at the end: the session this protects against is the one
     * that was killed or quit mid-paint, which gets no chance to clean up. Losing it means
     * re-opening straight into processing, with the frames the user never reached falling back
     * to the automatic horizon detection they had just declined.
     */
    private suspend fun recordStartupHorizonProgress(indices: List<Int>, position: Int) {
        writeToConfig {
            it.clearStartupHorizonFrameIndices()
                .addAllStartupHorizonFrameIndices(indices)
                // Set even when clearing: the daemon gates the pair on the position being
                // *present*, since a repeated field cannot be optional and an empty list would
                // otherwise be indistinguishable from a client that knows nothing about these.
                .setStartupHorizonFramePosition(position)
        }.join()
    }

    /**
     * Put the painter back on a hand-painted horizon selection the last session did not finish.
     *
     * The horizons already painted are on disk, so only the frames from the recorded position
     * on are left to do. Finishing them lands on the removal prompt, which starts the run the
     * ordinary way — which is the point: processing before the selection is done runs the
     * frames the user never reached with the automatic detection they had just declined.
     */
    private fun resumeStartupHorizonIfUnfinished(svm: SequenceViewModel, config: Config): Boolean {
        val indices = config.startupHorizonFrameIndicesList
        val position = config.startupHorizonFramePosition
        if (startupHorizonResumeFrame(indices, position, svm.frameCount) == null) {
            if (indices.isNotEmpty()) {
                Log.w("App") { "startup horizon selection at $position of $indices does not fit ${svm.frameCount} frames; not resuming" }
            }
            return false
        }
        Log.i("App") { "resuming hand painted horizon selection at ${position + 1} of ${indices.size}" }
        svm.beginStartupHorizon(indices, position)
        return true
    }

    // ---- "where this sequence left off" (macOS SequenceProgressModalView) ----
    private val _sequenceProgress = MutableStateFlow<SequenceProgress?>(null)

    /** How far the last run got, while the panel that says so is up; null otherwise. */
    val sequenceProgress: StateFlow<SequenceProgress?> = _sequenceProgress.asStateFlow()

    /**
     * Survey what the last run left on disk and put the panel up. Asked once, as the sequence is reopened, so the numbers are what that
     * run left and not a running count (a run started from the panel reports itself through the processing screen). A survey that fails
     * is not worth failing the open over: the user simply goes on to the frames.
     */
    private fun showSequenceProgress(svm: SequenceViewModel) {
        scope.launch {
            runCatching { sessions.getProgressSurvey() }
                .onSuccess { if (currentSequence === svm) _sequenceProgress.value = it }
                .onFailure { Log.w("App") { "could not survey the sequence's progress: ${it.message}" } }
        }
    }

    fun closeSequenceProgress() { _sequenceProgress.value = null }

    /** The panel's "Render video when processing finishes" checkbox: kept with the sequence, as the prompt's answer is. */
    fun setRenderVideoWhenProcessingFinishes(render: Boolean) {
        renderTickWrite = writeToConfig { RenderAnswer.answered(it, render, null) }
    }

    /**
     * The panel's Start/Finish Processing: the whole sequence rather than a range from the first unwritten frame, since the frames that
     * are not finished are not necessarily a contiguous tail (any frame can be reprocessed, and a stopped run leaves holes wherever its
     * workers happened to be) and a frame whose output is written is skipped anyway. Edit mode, where the frames and the progress are.
     * No render prompt first: the panel's checkbox has already answered it ([com.star.desktop.domain.ResumedRun.finishingEnd]).
     */
    fun finishProcessingOpenedSequence() {
        closeSequenceProgress()
        val sequence = currentSequence ?: return
        sequence.setMode(com.star.desktop.domain.InteractionMode.EDIT)
        val writing = configEdits.latest
        val ticking = renderTickWrite
        renderTickWrite = null
        scope.launch {
            writing?.join() // the run reads every setting asked for before it
            ticking?.join() // a tick still being written is the answer this run goes by
            configEdits.startIfStored(ticking) {
                if (currentSequence !== sequence) return@startIfStored
                val info = sessions.session.value
                val end = com.star.desktop.domain.ResumedRun.finishingEnd(
                    com.star.desktop.domain.ResumedRun.storedAnswer(info?.config), prefs.skipRenderPromptAfterProcessing,
                )
                armRenderQuestion(render = end.render, ask = end.ask, settings = com.star.desktop.ui.dialogs.storedVideoSettings(info))
                sequence.processAll()
            }
        }
    }

    /** The panel's Render Video. */
    fun renderVideoForOpenedSequence() {
        closeSequenceProgress()
        currentSequence?.setMode(com.star.desktop.domain.InteractionMode.EDIT)
        openRenderVideo()
    }

    /** The panel's Settings: the Processing Settings, in edit mode like the panel's other actions. */
    fun openSettingsForOpenedSequence() {
        closeSequenceProgress()
        currentSequence?.setMode(com.star.desktop.domain.InteractionMode.EDIT)
        openSettings()
    }

    /** Total frames in the open sequence — bounds the moving-horizon count stepper. */
    fun startupFrameCount(): Int = (currentSequence?.frameCount ?: 1).coerceAtLeast(1)

    /** The horizon count to offer for the open sequence, personalised by the stored preference. */
    fun preferredHorizonCount(): Int =
        preferredMovingHorizonCount(startupFrameCount(), prefs.movingHorizonCountMultiplier)

    /**
     * Remember that the user asked for [chosen] horizons on a sequence this long, so that a
     * sequence of a different length gets proportionally more or fewer next time. Called on every
     * step, so the preference survives even if the user abandons the prompt afterwards.
     */
    fun recordHorizonCount(chosen: Int) {
        prefs.setMovingHorizonCountMultiplier(movingHorizonCountMultiplier(chosen, startupFrameCount()))
    }

    /** "Back" on a startup prompt: return to the previous question without discarding later answers. */
    fun startupGoBack(step: StartupStep) {
        _startupStep.value = previousStartupStep(step, startupHasHorizon, startupCameraMoving)
    }

    /** "Advanced" gear on a prompt: open the settings. The answers so far are already in the config the dialog shows. */
    fun startupOpenAdvanced() {
        scope.launch {
            configEdits.latest?.join()
            _startupStep.value = null
            openSettings()
        }
    }

    /** Removal prompt "Start Processing": apply the chosen clean method + answers, then process. */
    fun startupStartProcessing(cleanMethod: CleanMethod, allowEarthAlignment: Boolean) {
        val divisor = divisorWrite
        val choices = applyRemovalChoices(cleanMethod, allowEarthAlignment)
        scope.launch {
            configEdits.startIfStored(divisor, choices) {
                divisorWrite = null // kept after a failure, so that another Start does not run with the old one
                _startupStep.value = null
                requestProcessAll()
            }
        }
    }

    /** Removal prompt "Close": dismiss the prompts without processing. The answers given stay in the config. */
    fun dismissStartup() { _startupStep.value = null }

    /**
     * Put the removal prompt's choices (a clean method, and the "Cars" toggle's earth alignment) into the live
     * session config. [allowEarthAlignment] defaults to true, matching the macOS behavior of earth alignment being
     * on by default.
     */
    private fun applyRemovalChoices(cleanMethod: CleanMethod? = null, allowEarthAlignment: Boolean = true): Deferred<String?> =
        configEdits.edit { withRemovalChoices(it, cleanMethod, allowEarthAlignment) }

    /** The order opens, closes and the quit happen in. */
    private val lifecycle = SessionLifecycle(scope) { sessions.close() }

    /** True from the moment a quit starts: the app says so and takes no input until it exits. */
    val quitting: StateFlow<Boolean> = lifecycle.quitting

    /** What the close still in progress interrupted, so that a quit during it still counts it (see [pendingWork]). */
    private var closingWork = PendingWork.NONE

    /** Counts the sources asked to be opened, so that one still being looked at when another is chosen is dropped. */
    private var openRequest = 0L

    fun openSequence(dir: String, outputDir: String? = null) =
        launchOpen(dir, video = false, promptStartup = true) { sessions.openSequenceStream(dir, initialConfigBeside(dir, savedDetectionType(), outputDir), it) }

    /** A sequence the user chose, waiting on the dialog that asks where its output and working files go and says what room they need. */
    private val _pendingSequence = MutableStateFlow<String?>(null)
    val pendingSequence: StateFlow<String?> = _pendingSequence.asStateFlow()

    /** What the menu and the start screen call: asks about the location first; [openSequence] is the open itself. */
    fun requestSequence(dir: String) { _pendingSequence.value = dir }
    fun cancelSequenceLocation() { _pendingSequence.value = null }
    fun confirmSequenceLocation(outputDir: String?) {
        val dir = _pendingSequence.value ?: return
        _pendingSequence.value = null
        openSequence(dir, outputDir)
    }

    /**
     * Open a saved config. One whose frames were deleted after rendering is not opened (there is no folder of frames for the daemon to read, and
     * it would fail on it): the panel that says so is shown instead. Anything else, including a config that only lost its working files, opens.
     */
    fun openConfig(path: String, thenProcess: Boolean = false) {
        val request = ++openRequest
        scope.launch {
            ensureConnected()
            // Another source was chosen while this one waited: it is the one to open.
            if (request != openRequest) return@launch
            val inspected = engine.client != null && showCleanedUpPanel(path, request)
            if (request != openRequest) return@launch
            if (inspected) {
                _error.value = null
                return@launch
            }
            launchOpen(path, video = false, afterOpen = if (thenProcess) ::resumeProcessing else null) { sessions.openConfigStream(path, it) }
        }
    }

    /**
     * The critical warning's "Restart Now" (macOS `restartAbandonedRun`): open again the sequence a run that was killed was working on, and carry
     * on processing it. Everything a resume needs is in the config that run wrote (which frames are finished is read off the disk), so this is the
     * ordinary re-open with the press of the button that follows it made for the user. Acknowledges first: the user has acted on the report, and
     * leaving the kind unacknowledged would let a second report put the same dialog back over the sequence that is loading.
     */
    fun restartAbandonedRun(configPath: String) {
        acknowledgeWarning()
        Log.i("App") { "restarting the run that stopped, from $configPath" }
        openConfig(configPath, thenProcess = true)
    }

    /**
     * Start processing the sequence that has just been opened again, with no question about rendering (it is a run being picked back up, and
     * "render a video afterwards?" is not what its button promised). Not over a hand-painted horizon selection the last session never finished: the
     * open has already put the painter back up, and processing now would run without the horizons the user asked to define.
     */
    private fun resumeProcessing() {
        val svm = currentSequence ?: return
        if (svm.horizonPaintMode.value) return
        svm.setMode(com.star.desktop.domain.InteractionMode.EDIT)
        armRenderQuestion(render = false, ask = com.star.desktop.domain.ResumedRun.asksAboutRenderingAtTheEnd(prefs.skipRenderPromptAfterProcessing))
        svm.processAll()
    }

    /** The "Load Video from URL…" dialog while it is open (macOS `DownloadVideoModel` in its sheet). */
    private val _downloadVideo = MutableStateFlow<com.star.desktop.domain.DownloadVideoModel?>(null)
    val downloadVideo: StateFlow<com.star.desktop.domain.DownloadVideoModel?> = _downloadVideo.asStateFlow()

    /** Open the dialog, defaulting to the folder the last download went to, or `~/Movies`. */
    fun openDownloadVideo() {
        val folder = prefs.string(LAST_DOWNLOAD_FOLDER_KEY)?.takeIf { it.isNotEmpty() }
            ?: com.star.desktop.domain.DownloadVideoModel.defaultFolder(System.getProperty("user.home").orEmpty())
        val model = com.star.desktop.domain.DownloadVideoModel(
            scope, folder,
            downloader = { url, destination ->
                val client = engine.client
                if (client == null) kotlinx.coroutines.flow.flow<com.star.proto.DownloadVideoProgress> { throw com.star.desktop.engine.StarRpcException(-1, localized("ui.engine_not_connected")) }
                else client.downloadVideo(url, destination)
            },
            onDone = { path ->
                prefs.setString(LAST_DOWNLOAD_FOLDER_KEY, java.io.File(path).parent)
                _downloadVideo.value = null
                openVideo(path)
            },
        )
        _downloadVideo.value = model
    }

    /** Close the dialog, stopping a download that is still going. */
    fun closeDownloadVideo() {
        _downloadVideo.value?.cancel()
        _downloadVideo.value = null
    }

    /** Output goes beside the video, as macOS puts it (the parent of the extracted frames' folder is the video's own folder), not in the daemon's hidden per-session scratch fallback. */
    fun openVideo(path: String) { _pendingVideo.value = path }

    /** A video the user chose, waiting on the import dialog that asks how its frames are written. */
    private val _pendingVideo = MutableStateFlow<String?>(null)
    val pendingVideo: StateFlow<String?> = _pendingVideo.asStateFlow()
    fun cancelVideoImport() { _pendingVideo.value = null }

    /**
     * The import dialog's answer: extract the pending video to frames as [options] say (in the format and compression chosen, and in the
     * background or not) and open it.
     */
    fun confirmVideoImport(options: com.star.desktop.domain.VideoImportOptions) {
        val path = _pendingVideo.value ?: return
        _pendingVideo.value = null
        openVideo(path, options)
    }

    /**
     * Open a video. With [com.star.desktop.domain.VideoImportOptions.extractInBackground] the engine answers once the first frame is out, so the
     * sequence screen comes up while the rest are still being extracted (it marks the frames that are not there yet).
     */
    fun openVideo(
        path: String,
        options: com.star.desktop.domain.VideoImportOptions = com.star.desktop.domain.VideoImportOptions(),
    ) = launchOpen(path, video = true, promptStartup = true) {
        sessions.openVideo(path, initialConfigBeside(path, savedDetectionType(), options.outputDir), options, it)
    }

    /**
     * The loading screen's Cancel: give up on the source being opened and go back to the start screen. Cancelling the job is what stops the
     * daemon (it is told, stops ffmpeg if it was decoding, and leaves no session behind). Does nothing once the open has finished, so a click
     * that races the last frame cannot leave a session open behind the start screen.
     */
    fun cancelOpen() {
        var wasOpening = false
        _screen.update { wasOpening = it is AppScreen.Opening; if (wasOpening) AppScreen.Initial else it }
        if (wasOpening) lifecycle.cancelOpen()
    }

    /**
     * [opened], the session just opened, with its GPU toggles as the user last set them on this machine, which win over whatever a re-opened
     * sequence's `config.json` was saved with (a new one starts from the daemon's defaults, on wherever a GPU is available). A toggle never chosen
     * is left as it is. Applied straight to the session, not through [updateSessionConfig], so it is not remembered again as if the user had just
     * changed it. A daemon that refuses it leaves the session as it opened.
     */
    private suspend fun withGpuPreferences(opened: SessionInfo): SessionInfo {
        val changes = GpuToggle.changesToMatch(prefs::gpu, opened.config) ?: return opened
        return try {
            sessions.updateConfig(changes)
            sessions.session.value ?: opened
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            Log.w("App") { "could not apply the saved GPU settings: ${e.message}" }
            opened
        }
    }

    /** Open a source from [source], which streams how it is going and ends with the session: shows that on the loading screen, then the sequence. */
    private fun launchOpen(
        path: String, video: Boolean, promptStartup: Boolean = false, afterOpen: (() -> Unit)? = null, openAnyway: Boolean = false,
        /** The open's stream; its argument is whether to open although another star has the sequence. */
        source: (Boolean) -> Flow<OpenProgress>,
    ) {
        openRequest++
        _sequenceInUse.value = null
        val name = java.io.File(path).name
        val starting = com.star.desktop.domain.LoadingProgress.starting(name, video)
        // One open at a time, and none until a close in progress has been answered: the loading screen says which it is waiting on.
        lifecycle.open(onWaiting = { _screen.value = AppScreen.Opening(starting.copy(finishingPrevious = true)) }) {
            ensureConnected()
            if (engine.client == null) {
                // Opening would only fail with "RPC error -1: engine not connected" — what the Windows
                // user kept getting. Show why the engine isn't there, with Restart, instead.
                // Disconnected is a shutdown cutting the start short, which is no failure to report.
                if (engine.status.value !is EngineStatus.Disconnected) showEngineDown()
                _screen.update { if (it is AppScreen.Opening) AppScreen.Initial else it }
                return@open
            }
            var progress = starting
            _screen.value = AppScreen.Opening(progress)
            try {
                // opening over an open session: cancel it, close it, then open
                closeOpenSession(onWaiting = { _screen.update { if (it is AppScreen.Opening) AppScreen.Opening(progress.copy(finishingPrevious = true)) else it } })
                _screen.update { if (it is AppScreen.Opening) AppScreen.Opening(progress) else it }
                var info: SessionInfo? = null
                source(openAnyway).collect { event ->
                    // Listed as soon as its config.json is there, so a load that is cancelled or quit during is still on the list.
                    if (RecentFromOpen.apply(event, prefs)) _recentFiles.value = prefs.recentFiles
                    if (event.kindCase == OpenProgress.KindCase.DONE) {
                        info = event.done
                    } else {
                        progress = progress.after(event)
                        // Only while the loading screen is still up: a Cancel has already put the start screen back.
                        _screen.update { if (it is AppScreen.Opening) AppScreen.Opening(progress) else it }
                    }
                }
                val opened = info ?: run { fail(localized(if (video) "ui.video_import_produced_no_session" else "ui.opening_produced_no_session")); return@open }
                if (_screen.value !is AppScreen.Opening) {
                    // Cancelled just as it finished: the daemon has a session nobody here will use.
                    withContext(NonCancellable) { runCatching { engine.client?.closeSession(opened.sessionId) } }
                    return@open
                }
                sessions.applySessionInfo(opened)
                val prepared = withGpuPreferences(opened)
                if (_screen.value !is AppScreen.Opening) return@open // closed while that was asked: the close has this session
                onOpened(path, prepared, promptStartup = promptStartup, showProgress = com.star.desktop.domain.ResumedRun.showsProgressPanel(resuming = afterOpen != null))
                afterOpen?.invoke()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                ensureActive() // a superseded or cancelled open has nothing to report
                if (refusedInUse(e) { launchOpen(path, video, promptStartup, afterOpen, openAnyway = true, source = source) }) return@open
                fail(e.message ?: localized(if (video) "ui.failed_to_import_video" else "ui.failed_to_open"))
            }
        }
    }

    // ---- another star has the sequence ----

    /** An open refused because another star ([client]: cli, gui, desktop or unknown) has the sequence; [retry] opens it all the same. */
    data class SequenceInUseNotice(val client: String, val retry: () -> Unit)

    private val _sequenceInUse = MutableStateFlow<SequenceInUseNotice?>(null)
    val sequenceInUse: StateFlow<SequenceInUseNotice?> = _sequenceInUse.asStateFlow()

    fun openSequenceAnyway() {
        val notice = _sequenceInUse.value ?: return
        _sequenceInUse.value = null
        notice.retry()
    }

    fun dismissSequenceInUse() { _sequenceInUse.value = null }

    /** Whether [error] is that refusal; if so puts its question up over the start screen. */
    private fun refusedInUse(error: Throwable, retry: () -> Unit): Boolean {
        if (error !is com.star.desktop.engine.StarRpcException || error.code != SEQUENCE_IN_USE) return false
        _sequenceInUse.value = SequenceInUseNotice(error.detail, retry)
        _screen.value = AppScreen.Initial
        return true
    }

    // ---- closing and quitting with work going (macOS `hasPendingWork`, AppDelegate, File ▸ Close) ----

    private val _closeConfirmation = MutableStateFlow<CloseConfirmation?>(null)

    /** The question up over the window before something that would interrupt work; null when none is. */
    val closeConfirmation: StateFlow<CloseConfirmation?> = _closeConfirmation.asStateFlow()

    /**
     * What leaving the app would interrupt: what the open sequence is doing ([sequenceWork]), or, while the engine is still closing the last one,
     * what that was doing.
     */
    fun pendingWork(): PendingWork =
        if (currentSequence == null && lifecycle.isClosing) closingWork else sequenceWork()

    /** What closing the open sequence would interrupt: a run, frames rendered again, a video encoded, edits not yet saved. */
    private fun sequenceWork(): PendingWork {
        val svm = currentSequence ?: return PendingWork.NONE
        return PendingWork(
            processing = svm.isProcessing.value, renderingFrames = svm.rendering.value, renderingVideo = isRendering, savingFrames = svm.pendingSaves.value,
            classifying = svm.classifying.value,
        )
    }

    /** What happens once the app is done, set by whoever owns the window (it exits the application). */
    var onQuit: () -> Unit = {}

    /** What the main window's close button does on this system ([MainWindowClose]); settable for a test. */
    var mainWindowClose: com.star.desktop.domain.MainWindowClose = com.star.desktop.domain.MainWindowClose.current

    private val _mainWindowVisible = MutableStateFlow(true)

    /** Whether the main window is showing; false after it was closed where the app keeps running, until it is raised again. */
    val mainWindowVisible: StateFlow<Boolean> = _mainWindowVisible.asStateFlow()

    /**
     * The main window's close button. Where the app stays running (macOS, as the gui does) this unloads the sequence, after asking if that would
     * interrupt anything ("Close Anyway"), and hides the window; elsewhere it is a quit.
     */
    fun requestCloseWindow() {
        if (mainWindowClose == com.star.desktop.domain.MainWindowClose.QUIT) { requestQuit(); return }
        val work = sequenceWork()
        if (work.isPending) _closeConfirmation.value = CloseConfirmation(CloseAction.CLOSE_WINDOW, work.description()) else closeWindowNow()
    }

    /** The app was raised (the Dock icon, Cmd-Tab) with its window gone: a fresh window, on the start screen, as the gui's reopens. */
    fun reopenMainWindow() { _mainWindowVisible.value = true }

    private fun closeWindowNow() {
        unloadSession()
        _mainWindowVisible.value = false
    }

    /** Cmd-Q (and Quit in the app menu): quit, after asking if that would interrupt anything. */
    fun requestQuit() {
        if (quitting.value) return
        val work = pendingWork()
        if (!work.isPending) {
            quitNow()
            return
        }
        _mainWindowVisible.value = true // the question is drawn in the window, which may have been closed
        _closeConfirmation.value = CloseConfirmation(CloseAction.QUIT, work.description())
    }

    /** File ▸ Close: close the sequence, after asking if that would interrupt anything. */
    fun requestCloseSession() {
        if (currentSequence == null) return
        val work = sequenceWork()
        if (work.isPending) _closeConfirmation.value = CloseConfirmation(CloseAction.CLOSE_SESSION, work.description()) else closeSession()
    }

    /** What File ▸ Open… was going to do, held while the question about the work it would interrupt is up. */
    private var pendingOpen: (() -> Unit)? = null

    /**
     * File ▸ Open Image Sequence…, Open Video…, Resume…: run [open], which asks the user what to open, once it is clear that nothing is
     * going to be interrupted, or the user has said it may be. Opening closes the sequence that is open, so it is held to the same question
     * as File ▸ Close (it used to close the session, run and all, without asking). Asked before the chooser, not after it, so no one picks
     * a file to be told it cannot be opened.
     */
    fun requestOpen(open: () -> Unit) {
        val work = sequenceWork()
        if (!work.isPending) {
            open()
            return
        }
        pendingOpen = open
        _closeConfirmation.value = CloseConfirmation(CloseAction.OPEN, work.description())
    }

    /** The question's yes: do what was asked, interrupting what is going. */
    fun confirmClose() {
        val asked = _closeConfirmation.value ?: return
        _closeConfirmation.value = null
        val open = pendingOpen
        pendingOpen = null
        when (asked.action) {
            CloseAction.QUIT -> quitNow()
            CloseAction.CLOSE_SESSION -> closeSession()
            CloseAction.CLOSE_WINDOW -> closeWindowNow()
            CloseAction.OPEN -> open?.invoke()
        }
    }

    /** The question's no: nothing is interrupted, and what was asked for is dropped with it. */
    fun cancelClose() {
        _closeConfirmation.value = null
        pendingOpen = null
    }

    /**
     * Quit: ask the engine to shut down first, so it writes out what is pending and clears its run marker. Killing it instead leaves the marker,
     * and the next launch reports a crash that did not happen (Windows has no gentler way to stop a process than the one the JVM's exit hook
     * uses). A close still in progress is waited for first, so that its saves finish; the shutdown itself waits a few seconds at most, and goes on
     * without the engine if it does not answer.
     */
    private fun quitNow() {
        sleepInhibitor.release()
        if (lifecycle.isClosing) _mainWindowVisible.value = true // so that "Quitting…" is seen for as long as it takes
        lifecycle.quit(CLOSE_WAIT_MS, QUIT_WAIT_MS, shutdown = { shutdown() }, exit = { onQuit() })
    }

    fun closeSession() {
        unloadSession()
    }

    /** Shows the start screen at once and closes the session behind it; the job is that close. */
    private fun unloadSession(): Job = lifecycle.unload {
        teardownForClose()
        lastResumePath = null // nothing is open, so a crash from here on has nothing to resume
        _screen.value = AppScreen.Initial
    }

    private fun teardownForClose() {
        if (currentSequence != null) closingWork = sequenceWork() else if (!lifecycle.isClosing) closingWork = PendingWork.NONE
        teardownSequence()
    }

    /**
     * End the open session completely: the UI side, then `Session.Close` on the daemon, which stops
     * its run and waits for it, writes out what is pending, and ends its streams. Opening a new
     * source goes through here first, so the old session is closed rather than just forgotten.
     */
    private suspend fun closeOpenSession(onWaiting: () -> Unit) {
        val wasOpen = sessions.sessionId != null
        teardownForClose()
        if (wasOpen) onWaiting()
        // A newer open cancels the wait, not the close: it runs on its own, and the newer open waits for it.
        lifecycle.close().join()
    }

    /**
     * The UI side of closing a session: stop its view model, cancel every coroutine started for it,
     * and reset the app-level state that only made sense for it (render prompts, open dialogs, the
     * startup answers, the version warning) so the next session starts clean.
     */
    private fun teardownSequence(openingNext: Boolean = false) {
        sleepInhibitor.release()
        currentSequence?.close()
        currentSequence = null
        horizonSubmission.close()
        sessionScope?.cancel()
        sessionScope = null
        // The pictures are cached by path, and the sequence may be processed again before it is reopened. After the cancel:
        // a load still running began under the old clear count, so it cannot put one back.
        imageCache.clear()

        preRenderFlow.reset()
        _showPreRenderPrompt.value = false
        _showPostRenderPrompt.value = false
        renderQuestion.disarm()
        divisorWrite = null
        renderTickWrite = null
        // A condition acknowledged about the sequence just closed is not acknowledged about the next, and a banner about it is not still up.
        bannerExpiry?.cancel()
        bannerExpiry = null
        _warningState.update { WarningRouting.reset(it, openingNext) }
        _showSettings.value = false
        _showCustomLimits.value = false
        _sequenceProgress.value = null
        _cleanupPrompt.value = null
        _cleanupInProgress.value = false
        _cleanedUpAfterRender.value = false
        renderJob?.cancel()
        _renderState.value = RenderState.Choosing
        _showRenderVideo.value = false
        _renderVideoAutoStart.value = false
        pendingRenderSettings = null
        _showOutlierWindow.value = false
        _showAlignmentWindow.value = false
        _showInfoDialog.value = false
        _startupStep.value = null
        _versionWarning.value = null
    }

    fun dismissError() { _error.value = null }

    /** Restart a crashed engine and re-open the last session from its config.json (§2.1 crash recovery). */
    fun restartEngine() {
        val resume = lastResumePath
        // A run that was going when the engine died is taken up again once the session is back: the user restarted the engine to carry on, and a
        // sequence reopened idle, with the run's progress still on the disk, would look as if the restart had lost it.
        val wasProcessing = currentSequence?.isProcessing?.value == true
        scope.launch {
            _engineDown.value = null
            _screen.value = AppScreen.Loading("ui.restarting_engine", null, null)
            val ok = engine.restart()
            if (!ok) {
                _screen.value = AppScreen.Initial
                showEngineDown()
                return@launch
            }
            if (resume != null && java.io.File(resume).exists()) {
                _screen.value = AppScreen.Loading("ui.resuming_session", resume, null)
                try {
                    onOpened(resume, sessions.openConfig(resume), addToRecent = false, showProgress = com.star.desktop.domain.ResumedRun.showsProgressPanel(resuming = wasProcessing))
                    if (wasProcessing) resumeProcessing()
                } catch (e: Throwable) {
                    // another star took the sequence while the engine was down
                    val refused = refusedInUse(e) {
                        launchOpen(resume, video = false, afterOpen = if (wasProcessing) ::resumeProcessing else null, openAnyway = true) {
                            sessions.openConfigStream(resume, it)
                        }
                    }
                    if (!refused) fail(e.message ?: localized("ui.failed_to_resume_the_session_after_the_restart"))
                }
            } else {
                _screen.value = AppScreen.Initial
            }
        }
    }

    /** Raise the engine-down overlay with whatever the engine said about its death. */
    private fun showEngineDown() {
        _engineDown.value = (engine.status.value as? EngineStatus.Failed)?.message ?: localized("ui.engine_stopped")
    }

    /** Give up on a crashed engine: close the dead session and return to the start screen. */
    fun dismissEngineDown() {
        _engineDown.value = null
        teardownSequence()
        lastResumePath = null
        val _ = runCatching { sessions.clearLocal() }
        _screen.value = AppScreen.Initial
    }

    fun removeRecent(path: String) {
        prefs.removeRecentFile(path)
        _recentFiles.value = prefs.recentFiles
    }

    suspend fun shutdown() = engine.shutdown()

    private fun onOpened(path: String, info: SessionInfo, addToRecent: Boolean = true, promptStartup: Boolean = false, showProgress: Boolean = true) {
        // Normally the open has already closed what was open; this is for the restart-after-crash route,
        // where the old session died with the engine. Before anything below sets state for the new one.
        teardownSequence(openingNext = true)
        // The session's on-disk config.json — the resume path for crash recovery (cross-client
        // resume). Reported by the daemon rather than built from the scratch dir: a session
        // opened from a config keeps writing to the caller's own file, which is somewhere
        // else entirely, so the constructed path named a file nothing ever wrote and
        // restartEngine() gave up on a session that was perfectly resumable.
        val configPath = info.configJsonPath.ifEmpty { "${info.scratchSessionDir}/config.json" }
        lastResumePath = configPath
        if (addToRecent) {
            // The config, whatever was opened: that is what the macOS app records, and what either client
            // opens a recent entry as, resuming the session rather than starting a fresh one (with its
            // startup questions, and a video decoded again) from the folder or video it came from.
            prefs.addRecentFile(configPath)
            _recentFiles.value = prefs.recentFiles
        }
        _engineDown.value = null
        // Warn if the session was last written by a different engine version (req #4).
        val engineVer = (engine.status.value as? EngineStatus.Connected)?.daemonVersion
        _versionWarning.value = com.star.desktop.util.versionMismatchWarning(info.config.starVersion, engineVer)
        val sessionScope = CoroutineScope(scope.coroutineContext + SupervisorJob(scope.coroutineContext[Job]))
        this.sessionScope = sessionScope
        val proc = ProcessingRepository(sessionScope) { engine.client }
        // Fire the post-processing render prompt when a prompted process-all run reaches "done"; a
        // run the user stopped must not leave it armed for whichever run reaches "done" next.
        sessionScope.launch {
            proc.sequenceState.collect {
                when (it) {
                    "done" -> { endRun(RunOutcome.FINISHED); handleProcessingDone() }
                    // A stopped or failed run is not one to offer a render for.
                    "error" -> { endRun(RunOutcome.FAILED); renderQuestion.disarm() }
                    "cancelled" -> renderQuestion.disarm()
                }
            }
        }
        sessionScope.launch { proc.errors.collect(::report) }
        sessionScope.launch { proc.processing.collect { if (it) startRun() } }
        val svm = SequenceViewModel(sessionScope, info, frameRepo, proc, outlierRepo, imageCache, export, horizonRepo, onError = ::report, prefs = prefs,
            alignmentSource = { alignmentRepo.sequence(info.sessionId, includeHomography = false, includePreviews = false) })
        // A source opened for the first time starts in edit mode (macOS); one resumed from its config in scrub mode, where it was left.
        svm.setMode(com.star.desktop.domain.InteractionMode.onOpening(freshSource = promptStartup))
        when (autoMode) {
            "edit" -> svm.setMode(com.star.desktop.domain.InteractionMode.EDIT)
            "grid" -> svm.setMode(com.star.desktop.domain.InteractionMode.GRID)
            "align" -> toggleAlignmentWindow()
            "horizon" -> { svm.setMode(com.star.desktop.domain.InteractionMode.EDIT); svm.toggleHorizonPaint() }
            "info" -> openInfoDialog()                  // dev hook: screenshot the Info dialog
            "prerender" -> { preRenderFlow.open(); _showPreRenderPrompt.value = true }   // dev hook: screenshot the pre-render prompt
            "postrender" -> _showPostRenderPrompt.value = true // dev hook: screenshot the post-render prompt
            "multiselect" -> svm.openMultiSelect(SequenceViewModel.RectSelection(100f, 100f, 400f, 400f)) // dev hook
            "settings" -> openSettings() // dev hook: screenshot the Processing Settings dialog
            "startup" -> _startupStep.value = StartupStep.HORIZON // dev hook: startup prompts
            "removal" -> _startupStep.value = StartupStep.REMOVAL // dev hook: the last startup prompt
            "progress" -> showSequenceProgress(svm) // dev hook: screenshot the reopened-sequence panel
            else -> Unit
        }
        autoFrame?.let { svm.setCurrentIndex(it) }
        svm.openOutlierWindow = { _showOutlierWindow.value = true }
        currentSequence = svm
        _screen.value = AppScreen.Sequence(svm)
        // The machine is not to fall asleep under a run, a render or a video extraction, but may when a sequence is merely open (macOS does the same).
        val sleepGuard = com.star.desktop.util.WorkSleepGuard(sleepInhibitor)
        sessionScope.launch {
            kotlinx.coroutines.flow.combine(svm.isProcessing, renderState, svm.extraction, svm.extractedFrames) { processing, render, extraction, frames ->
                Triple(processing, render.isRendering, extraction != null && !extraction.complete && extraction.error.isEmpty() && frames != null)
            }.collect { (processing, rendering, extracting) -> sleepGuard.update(processing, rendering, extracting) }
        }
        // Fresh source → walk the startup prompts (skipped for config resume + dev auto-open hooks).
        if (promptStartup && autoMode == null) {
            _startupStep.value = StartupStep.HORIZON
        } else if (autoMode == null) {
            // A config resume. Normally there is nothing to prompt for — the config already
            // carries the answers. The exception is a hand-painted horizon selection the last
            // session never finished, which has to come before processing rather than after.
            // The panel waits for that: a run started now would fall back to the automatic horizon detection they had declined.
            val painting = resumeStartupHorizonIfUnfinished(svm, info.config)
            if (!painting && showProgress) showSequenceProgress(svm)
        }
    }

    /** Show an error over whatever screen is up (macOS `report(error:)`); unlike [fail], leaves the screen alone. */
    fun report(message: String) {
        Log.w("App") { message }
        _error.value = message
    }

    private fun fail(message: String) {
        Log.w("App") { message }
        _error.value = message
        _screen.value = AppScreen.Initial
    }

    private suspend fun ensureConnected() {
        if (engine.client != null) return
        // Returns once the handshake has resolved, also when another caller's start is the one under way; otherwise an immediate open
        // (e.g. auto-open or a fast click) would race the connection and fail with "engine not connected".
        engine.start()
    }

    // Keep this the last member of the class. It may open a source at once (`autoOpenPath`), which runs most of the
    // open synchronously, and it starts coroutines: a property declared below it would still be null then, and
    // its initializer would afterwards reset whatever the open had put there.
    init {
        scope.launch { engine.start() }
        // Once, when the engine has said what version this is.
        scope.launch {
            val connected = engine.status.first { it is EngineStatus.Connected } as EngineStatus.Connected
            _newRelease.value = releaseCheck(connected.daemonVersion)
        }
        // A fresh engine starts at its own log level: the one chosen in the Debug window is said to it again.
        scope.launch { engine.status.collect { if (it is EngineStatus.Connected) debugLog.reapplyToEngine() } }
        // Asking for the uploads' progress is what carries on those left unfinished.
        if (resumeHorizonUploads) {
            scope.launch { engine.status.collectLatest { if (it is EngineStatus.Connected) horizonUploads.resume() } }
        }
        scope.launch {
            // Latest wins: these describe the machine's current state, so an older one being
            // replaced by a newer is right. The user can dismiss, and the next one re-raises.
            engine.warnings.collect { report(it) }
        }
        scope.launch {
            engine.status.collect { st ->
                // Engine died: say why and offer Restart. With a session open, don't tear it down yet —
                // restart re-opens it via OpenConfig. On the start screen this is the only place the
                // reason appears at all: an engine that failed to come up used to show just a red
                // "engine stopped" badge, and the user found out only by trying to open something and
                // getting "RPC error -1: engine not connected". A deliberate stop or
                // restart never publishes Failed.
                if (st is EngineStatus.Failed && _screen.value !is AppScreen.Loading && _screen.value !is AppScreen.Opening) {
                    _engineDown.value = st.message
                }
            }
        }
        if (autoOpenPath != null) {
            when (com.star.desktop.ui.initial.inferOpenKind(autoOpenPath)) {
                com.star.desktop.ui.initial.OpenKind.SEQUENCE -> openSequence(autoOpenPath)
                com.star.desktop.ui.initial.OpenKind.VIDEO -> openVideo(autoOpenPath, com.star.desktop.domain.VideoImportOptions())
                com.star.desktop.ui.initial.OpenKind.CONFIG -> openConfig(autoOpenPath)
            }
        }
    }
}

/** Apply the settings; only when that worked close the sheet and process, otherwise report and leave the sheet open. */
internal suspend fun applySettingsThenProcess(update: suspend () -> Unit, report: (Throwable) -> Unit, close: () -> Unit, process: () -> Unit) {
    try {
        update()
    } catch (e: kotlinx.coroutines.CancellationException) {
        throw e
    } catch (e: Throwable) {
        report(e)
        return
    }
    close()
    process()
}
