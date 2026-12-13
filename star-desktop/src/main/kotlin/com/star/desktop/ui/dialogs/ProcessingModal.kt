package com.star.desktop.ui.dialogs

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.ui.graphics.graphicsLayer
import com.star.desktop.ui.components.ArtImage
import com.star.desktop.ui.components.StarArt
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.domain.FrameStateCounts
import com.star.desktop.domain.newestComplete
import com.star.desktop.domain.longestCompleteRun
import com.star.desktop.domain.FLIPBOOK_CAPACITY
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.graphics.asComposeImageBitmap
import androidx.compose.ui.graphics.asSkiaBitmap
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import androidx.compose.foundation.Image
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.snapshotFlow
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.onEach
import com.star.desktop.util.Log
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.layout.ContentScale
import kotlinx.coroutines.delay
import com.star.desktop.domain.ProcessingHeadline
import com.star.desktop.domain.ProcessingStepsInfo
import com.star.desktop.domain.StepRateTracker
import com.star.desktop.domain.StepRow
import com.star.desktop.i18n.localized
import com.star.desktop.ui.app.AppViewModel
import com.star.desktop.ui.components.AlignmentInfoButton
import com.star.desktop.ui.components.AlignmentInfoOverlay
import com.star.desktop.ui.components.DeviationChart
import com.star.desktop.ui.components.GlyphButton
import com.star.desktop.ui.components.HoverTip
import com.star.desktop.ui.components.StepsInfoButton
import com.star.desktop.ui.components.StepsInfoOverlay
import com.star.desktop.ui.components.widestWord
import com.star.desktop.ui.components.defaultAction
import com.star.desktop.ui.sequence.SequenceViewModel
import com.star.desktop.ui.theme.StarColors
import com.star.desktop.ui.theme.StarShapes

private val NAME_WIDTH = 180.dp
private val NUMBER_WIDTH = 46.dp
/** The time-left column between each bar and its counts. */
private val ETA_WIDTH = 56.dp
/** The least the modal is ever wide; a language whose column headings need more makes it wider (see [processingModalContentWidth]). */
val PROCESSING_MODAL_MIN_WIDTH = 480.dp
/** What the modal's own padding takes off its width: 20dp for the card and 20dp for the scrolling steps, each side. */
private val PROCESSING_MODAL_PADDING = 80.dp
private val ROW_GAP = 12.dp
/** The bar is the cell that gives way, but not below this. */
private val MIN_BAR_WIDTH = 80.dp

/**
 * The widths of the step rows' columns, which every row shares so the numbers line up under their headings. Each is the constant it always was,
 * or more when a word of its text (a heading, a step name) is wider: a cell narrower than a word breaks the word in two.
 */
internal class ProcessingColumns(val name: Dp, val number: Dp, val eta: Dp) {
    val count: Dp get() = number * 3
    /** Every column and the gaps between them, with the bar at its least. */
    val required: Dp get() = name + eta + count + ROW_GAP * 4 + MIN_BAR_WIDTH
}

@Composable
internal fun rememberProcessingColumns(rows: List<StepRow>, extraction: Boolean = false): ProcessingColumns {
    val headings = widestWord(listOf(localized("ui.queued"), localized("ui.running"), localized("ui.done")), 12.sp)
    val ofM = widestWord(listOf(localized("ui.n_of_m_complete", 99999, 99999)), 12.sp)
    // The heading may wrap at its space; an estimate is one line, as long as the longest the column shows ("9 h 59 min").
    val eta = maxOf(widestWord(listOf(localized("ui.time_left")), 12.sp), widestWord(listOf(ProcessingHeadline.duration(9 * 3600.0 + 59 * 60)), 12.sp, wholeText = true))
    val names = widestWord(rows.map { it.name } + (if (extraction) listOf(localized("ui.processing_step_extracting_video")) else emptyList()), 13.sp)
    // The count under the extraction row is three number columns wide, so the widest word of "n of m complete" sets a third of it.
    return ProcessingColumns(maxOf(NAME_WIDTH, names), maxOf(NUMBER_WIDTH, headings, ofM / 3), maxOf(ETA_WIDTH, eta))
}

/** The width of the steps' list at the least the modal is: the width the test lays the rows out at. */
internal fun processingModalContentWidth(columns: ProcessingColumns): Dp = maxOf(PROCESSING_MODAL_MIN_WIDTH, columns.required + PROCESSING_MODAL_PADDING) - PROCESSING_MODAL_PADDING
/** For what is finished or has nothing left: quieter than the white of what is live. */
private val SETTLED = Color(0.68f, 0.68f, 0.68f)

/**
 * Whether this run's plan is complete, which is what the report's `graph_built` says. A report arrives as soon as the run starts, with every
 * step listed and nothing done, so having one is not having a plan: until the plan is built the headline reads "planning", not "finishing up"
 * (macOS: `graphBuildsCompleted > processingBuildCount`).
 */
internal fun hasPlan(report: com.star.proto.StepProgress?): Boolean = report?.graphBuilt == true

/**
 * Processing progress screen (macOS `ProcessingModalView`): what each step of the run is doing, in one bar each (done, running, still
 * queued) with "N of M complete" and what the step is on hover, how many frames are finished, how much of this Mac the run may use,
 * a Stop (cancels the run) and a Dismiss that only hides this screen: the run keeps going, so the user can look at the frames that are done.
 */
@Composable
fun ProcessingModal(app: AppViewModel, svm: SequenceViewModel) {
    val frameStates by svm.frameStates.collectAsState()
    val report by svm.stepProgress.collectAsState()
    val rows = StepRow.of(report)
    val counts = FrameStateCounts(frameStates, svm.frameCount)
    val extraction by svm.extraction.collectAsState()
    // Fed each time the counts change; not state the screen draws, so updating it asks for no further pass.
    val rates = remember { StepRateTracker() }
    val paused by svm.isPaused.collectAsState()
    rates.setPaused(paused)
    rates.observe(rows)
    val headline = ProcessingHeadline.text(rows, extraction, hasPlan(report), counts.complete, svm.frameCount, paused)
    val overall = ProcessingHeadline.overallText(rows) { rates.secondsRemaining(it) }
    val estimates = rows.mapNotNull { row -> rates.secondsRemaining(row)?.let { row.type to it } }.toMap()
    val session by app.sessions.session.collectAsState()
    val cameraMoving = session?.config?.tripodHeadWasMoving == true
    var showingInfo by remember { mutableStateOf(false) }
    var showingStepsInfo by remember { mutableStateOf(false) }
    val settingsUp by app.showSettings.collectAsState()

    // Return is the Preview button, the sheet's default one in the gui; the keyboard comes back here when the settings close.
    // The tag is on the scrim, which merges the sheet's texts into its own node: one on a text inside it is not found.
    val columns = rememberProcessingColumns(rows, extraction = extraction?.active == true)
    val minWidth = processingModalContentWidth(columns) + PROCESSING_MODAL_PADDING
    val scrim = Modifier.fillMaxSize().background(StarColors.scrim).clickable(enabled = false) {}
        .testTag("processing.modal")
        .defaultAction({ processingModalDefaultAction(app.showSettings.value, svm::dismissProcessingModal) }, refocusOn = settingsUp)
    Box(scrim, contentAlignment = Alignment.Center) {
        Column(
            Modifier
                .widthIn(min = minWidth, max = maxOf(640.dp, minWidth))
                .padding(20.dp)
                .clip(StarShapes.card)
                .background(StarColors.prefsCard),
        ) {
            ProcessingHeader(
                frameStatus = report?.status?.takeIf { it.isNotEmpty() } ?: localized("progress.frames_complete", counts.complete, svm.frameCount),
                overall = overall,
                headline = headline,
                thumbnail = {
                    ProcessingFrameThumbnail(svm, FrameStateCounts.newestComplete(frameStates), FrameStateCounts.longestCompleteRun(frameStates))
                },
                resources = {
                    ResourceProfileControl(app, com.star.desktop.domain.ResourceStatus.text(report), statusWidth = rememberResourceStatusWidth())
                },
            )
            HorizontalDivider(color = StarColors.cellDefault)

            Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(20.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                StepsView(rows, hasReport = report != null, extraction = extraction, estimates = estimates, onInfo = { showingStepsInfo = true })
                HorizontalDivider(color = StarColors.cellDefault)
                AlignmentSection(app, svm) { showingInfo = true }
            }

            HorizontalDivider(color = StarColors.cellDefault)
            Row(Modifier.fillMaxWidth().padding(20.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                RunControls(paused, svm::cancelProcessing, svm::pauseProcessing, svm::resumeProcessing)
                PreviewFooter(svm::dismissProcessingModal, app::openSettings, Modifier.weight(1f))
            }
        }
        if (showingInfo) AlignmentInfoOverlay(cameraMoving) { showingInfo = false }
        // What the Steps list shows, in the order the daemon sends the rows (which does not shuffle as steps move from Done to Processing).
        if (showingStepsInfo) {
            val info = ProcessingStepsInfo.of(cameraMoving, session?.config?.cleanMethod, rows.map { it.type }, extraction?.active == true)
            StepsInfoOverlay(info) { showingStepsInfo = false }
        }
    }
}

/**
 * The footer's left-hand side: Stop Processing, and under it Pause Processing, which reads Resume Processing while the run is [paused]. Stacked,
 * so that the two long labels leave the Preview side its room.
 */
@Composable
fun RunControls(paused: Boolean, onStop: () -> Unit, onPause: () -> Unit, onResume: () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        HoverTip(localized("ui.cancel_all_pending_processing_operations")) {
            RunButton(localized("ui.stop_processing"), Color.Red.copy(alpha = 0.8f), "processing.stop") { onStop() }
        }
        HoverTip(localized(if (paused) "ui.resume_processing_help" else "ui.pause_processing_help")) {
            RunButton(
                localized(if (paused) "ui.resume_processing" else "ui.pause_processing"),
                if (paused) StarColors.accent else Color(0.4f, 0.4f, 0.4f), "processing.pause",
            ) { if (paused) onResume() else onPause() }
        }
    }
}

@Composable
private fun RunButton(label: String, color: Color, tag: String, onClick: () -> Unit) {
    Text(
        label,
        color = Color.White, fontSize = 13.sp,
        modifier = Modifier
            .testTag(tag)
            .clip(RoundedCornerShape(6.dp))
            .background(color)
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 5.dp),
    )
}

/** The Preview button's least width: wide enough for "Preview" at the button's padding, and the floor for a short translation. */
val PREVIEW_BUTTON_MIN_WIDTH = 104.dp

/** Return on the processing screen is Preview, except under the settings opened from it, where it must not hide the screen they return to. */
internal fun processingModalDefaultAction(settingsUp: Boolean, preview: () -> Unit) {
    if (!settingsUp) preview()
}

/**
 * The footer's right-hand side: what Preview does, the Preview button (Return is the same button, from the scrim), and right of it the gear that
 * opens the processing settings over this screen.
 */
@Composable
fun PreviewFooter(onPreview: () -> Unit, onSettings: () -> Unit, modifier: Modifier = Modifier, label: String = localized("ui.preview")) {
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(16.dp, Alignment.End), verticalAlignment = Alignment.CenterVertically) {
        // The button is measured first and keeps the width its label needs; the help text is the part that wraps when the dialog is narrow.
        Text(
            localized("ui.preview_while_processing_help"), color = StarColors.white, fontSize = 11.sp,
            textAlign = androidx.compose.ui.text.style.TextAlign.End, modifier = Modifier.weight(1f, fill = false).widthIn(max = 320.dp).testTag("processing.previewHelp"),
        )
        HoverTip(localized("ui.preview_while_processing_help")) {
            Button(onClick = onPreview, colors = ButtonDefaults.buttonColors(containerColor = StarColors.accent),
                contentPadding = PaddingValues(horizontal = 20.dp, vertical = 8.dp),
                modifier = Modifier.widthIn(min = PREVIEW_BUTTON_MIN_WIDTH).testTag("processing.previewButton"),
            ) {
                // One line in any language: the button is as wide as the label, not the label as wide as the room left over.
                Text(label, maxLines = 1, softWrap = false, modifier = Modifier.testTag("processing.previewLabel"))
            }
        }
        GlyphButton("⚙", localized("ui.processing_settings"), onSettings, Modifier.testTag("processing.settings"), size = 34, fontSize = 22, tint = StarColors.white)
    }
}

/** One bar per processing step, stacked in the order the daemon sends them (also drawn by the reopened-sequence panel, over what was found on disk). */
@Composable
internal fun StepsView(
    rows: List<StepRow>, hasReport: Boolean, extraction: com.star.proto.FrameExtraction? = null, estimates: Map<String, Double> = emptyMap(),
    onInfo: (() -> Unit)? = null,
) {
    val cols = rememberProcessingColumns(rows, extraction = extraction != null && extraction.active)
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(localized("ui.steps"), color = StarColors.white, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
            // The explanation of the steps; the reopened-sequence panel draws this list too, and has no run to explain.
            if (onInfo != null) StepsInfoButton(onInfo)
        }
        // Extracting the video's frames comes first, above the horizon, for frames that are being extracted from a video.
        if (extraction != null && extraction.active) ExtractionRowView(extraction, cols)
        when {
            // Nothing reported yet: the run is still being planned.
            !hasReport -> Text("…", color = StarColors.textSecondary, fontSize = 12.sp)
            // Every step turned out to have nothing left to do (a re-run over a sequence that is already finished).
            rows.isEmpty() -> Text(localized("ui.nothing_to_do"), color = StarColors.textSecondary, fontSize = 12.sp)
            else -> {
                // Done above, Processing beneath it, each heading only while it has rows: a finishing step moves from one list to the other.
                val (done, processing) = rows.partition { it.isDone }
                if (done.isNotEmpty()) {
                    GroupHeader(localized("ui.done"), showsCounts = true, cols)
                    done.forEach { StepRowView(it, isDone = true, estimates[it.type], cols) }
                }
                if (processing.isNotEmpty()) {
                    GroupHeader(localized("ui.processing"), showsCounts = done.isEmpty(), cols)
                    processing.forEach { StepRowView(it, isDone = false, estimates[it.type], cols) }
                }
            }
        }
    }
}

/** A sub-label over a group of rows; the first one on screen also names the three number columns, which line up with every row below. */
@Composable
private fun GroupHeader(title: String, showsCounts: Boolean, cols: ProcessingColumns) {
    Row(Modifier.fillMaxWidth().padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(ROW_GAP)) {
        Text(title, color = StarColors.textSecondary, fontSize = 12.sp, modifier = Modifier.weight(1f))
        if (showsCounts) {
            EtaColumn(localized("ui.time_left"), cols, StarColors.textSecondary, heading = true)
            CountColumns(localized("ui.queued"), localized("ui.running"), localized("ui.done"), List(3) { StarColors.textSecondary }, cols, heading = true)
        }
    }
}

/**
 * The queued, running and done columns. A [heading] is a word or two that may wrap at its space onto a second line (the column is as wide as its
 * widest word); the numbers under it are one line each.
 */
@Composable
private fun CountColumns(queued: String, running: String, done: String, colors: List<Color>, cols: ProcessingColumns, heading: Boolean = false) {
    Row {
        for ((index, text) in listOf(queued, running, done).withIndex()) {
            Text(text, color = colors[index], fontSize = 12.sp, maxLines = if (heading) 2 else 1, softWrap = heading, textAlign = androidx.compose.ui.text.style.TextAlign.End, modifier = Modifier.width(cols.number))
        }
    }
}

/** The time left for a step, in the column beside its bar; empty until there is a rate to go on. */
@Composable
private fun EtaColumn(text: String, cols: ProcessingColumns, color: Color = Color.White, heading: Boolean = false) {
    Text(text, color = color, fontSize = 12.sp, maxLines = if (heading) 2 else 1, softWrap = heading, textAlign = androidx.compose.ui.text.style.TextAlign.End, modifier = Modifier.width(cols.eta))
}

private fun etaText(seconds: Double?): String = if (seconds == null || !seconds.isFinite()) "" else ProcessingHeadline.duration(seconds)

@Composable
private fun ExtractionRowView(e: com.star.proto.FrameExtraction, cols: ProcessingColumns) {
    val name = localized("ui.processing_step_extracting_video")
    HoverTip(name) {
        Row(Modifier.fillMaxWidth().testTag("processing.extraction"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(ROW_GAP)) {
            Text(name, color = StarColors.white, fontSize = 13.sp, maxLines = 2, modifier = Modifier.width(cols.name))
            val done = if (e.total > 0) (e.extracted.toFloat() / e.total).coerceIn(0f, 1f) else 0f
            Row(Modifier.weight(1f).height(14.dp).clip(RoundedCornerShape(4.dp)).background(Color(0.32f, 0.32f, 0.32f))) {
                if (done > 0f) Box(Modifier.weight(done).fillMaxHeight().background(StarColors.green))
                if (done < 1f) Box(Modifier.weight(1f - done).fillMaxHeight())
            }
            EtaColumn(if (e.complete || !e.etaKnown) "" else etaText(e.etaSeconds), cols)
            Text(
                localized("ui.n_of_m_complete", e.extracted, e.total),
                color = StarColors.white, fontSize = 12.sp, maxLines = 2,
                textAlign = androidx.compose.ui.text.style.TextAlign.End, modifier = Modifier.width(cols.count),
            )
        }
    }
}

@Composable
internal fun StepRowView(step: StepRow, isDone: Boolean, secondsLeft: Double?, cols: ProcessingColumns) {
    HoverTip(step.help) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(ROW_GAP)) {
            Text(step.name, color = if (!step.hasWork) StarColors.textSecondary else if (isDone) SETTLED else StarColors.white, fontSize = 13.sp, maxLines = 2, modifier = Modifier.width(cols.name))
            StepBar(step, Modifier.weight(1f))
            EtaColumn(if (isDone) "" else etaText(secondsLeft), cols)
            // A step with no operations is only on screen while the plan is still being worked out, so this says "not known yet".
            // A column goes quiet when it has nothing to say: nothing queued, nothing running, or everything done.
            if (step.hasWork) CountColumns(
                "${step.queued}", "${step.running}", "${step.completed}",
                listOf(
                    if (step.queued == 0) SETTLED else StarColors.white,
                    if (step.running == 0) SETTLED else StarColors.white,
                    if (step.completed == step.total) SETTLED else StarColors.white,
                ),
                cols,
            )
            else Text("—", color = StarColors.textSecondary, fontSize = 12.sp, textAlign = androidx.compose.ui.text.style.TextAlign.End, modifier = Modifier.width(cols.count))
        }
    }
}

/** Done, then running, then what is still queued as the track behind them: the same three colours as the left panel's progress bar. */
@Composable
private fun StepBar(step: StepRow, modifier: Modifier = Modifier) {
    Row(modifier.height(14.dp).clip(RoundedCornerShape(4.dp)).background(Color(0.32f, 0.32f, 0.32f))) {
        if (step.doneFraction > 0f) Box(Modifier.weight(step.doneFraction).fillMaxHeight().background(StarColors.green))
        if (step.runningFraction > 0f) Box(Modifier.weight(step.runningFraction).fillMaxHeight().background(StarColors.yellow))
        val rest = 1f - step.doneFraction - step.runningFraction
        if (rest > 0f) Box(Modifier.weight(rest).fillMaxHeight())
    }
}

/**
 * "Use of this Mac": Full, Balanced, Light, or Custom (whose limits are in the settings). Changing it reaches a run in progress. Here, in the
 * settings sheet, and in the right panel's Processing section, where the gui has it (Q5). [stacked] puts the four choices one under another,
 * left-aligned: the right panel is about 150 pixels wide, and four in a row wrapped "Light" to a letter a line and pushed "Custom…" out of sight
 * (the gui stacks them there for the same reason).
 */
@Composable
internal fun ResourceProfileControl(app: AppViewModel, status: String? = null, stacked: Boolean = false, statusWidth: Dp? = null) {
    val session by app.sessions.session.collectAsState()
    val current = com.star.desktop.domain.ResourceProfiles.profileOf(session?.config)
    ResourceProfileContent(current, status, stacked, statusWidth) { profile ->
        app.setResourceProfile(profile)
        // Custom is chosen and its limits come up to be edited, as in the gui.
        if (profile == com.star.desktop.domain.ResourceProfiles.CUSTOM) app.openCustomLimits()
    }
}

/**
 * The width of the "Limited by" line where it is fixed (the processing modal, where the thumbnail beside the control must not move): that of
 * the longest thing it says in this language. A disk's volume name is not known in advance and wraps within it. The gui's
 * `ResourceStatusLayout` is the same.
 */
@Composable
internal fun rememberResourceStatusWidth(): Dp =
    // The label above is part of the control's width anyway, so the line may use that much.
    widestWord(resourceStatusCandidates() + localized("ui.use_of_this_mac"), 11.sp, wholeText = true)

/** Everything the status line can say, the disk's without its volume's name. The resources' names are StarCore's. */
internal fun resourceStatusCandidates(): List<String> =
    listOf(localized("ui.use_status_none")) + listOf("disk ", "GPU", "CPU", "memory").map { localized("ui.use_status_limited", it) }

/** What [ResourceProfileControl] draws, over values; a [statusWidth] gives the status line that width whatever it says. */
@Composable
internal fun ResourceProfileContent(current: String, status: String?, stacked: Boolean, statusWidth: Dp?, onChoose: (String) -> Unit) {
    @Composable fun Choice(profile: String, key: String) {
        val selected = current == profile
        Text(
            localized(key),
            color = if (selected) Color.White else StarColors.textPrimary, fontSize = 11.sp,
            modifier = Modifier
                .clip(RoundedCornerShape(5.dp))
                .background(if (selected) StarColors.accent else StarColors.cellDefault)
                .clickable { onChoose(profile) }
                .padding(horizontal = 8.dp, vertical = 3.dp),
        )
    }
    Column(horizontalAlignment = if (stacked) Alignment.Start else Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        HoverTip(localized("ui.use_of_this_mac_help")) {
            Text(localized("ui.use_of_this_mac"), color = StarColors.textSecondary, fontSize = 11.sp)
        }
        if (stacked) {
            for ((profile, key) in com.star.desktop.domain.ResourceProfiles.choices) Choice(profile, key)
        } else {
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                for ((profile, key) in com.star.desktop.domain.ResourceProfiles.choices) Choice(profile, key)
            }
        }
        // "Limited by: GPU" while a run is going (the gui samples the governor every five seconds; the daemon reports it with the steps).
        if (statusWidth != null) {
            // Always two lines, whatever there is to say, so the height holds too (a taller heading would move the whole modal). A very
            // long volume name is cut off, and hovering shows all of it.
            HoverTip(status ?: localized("ui.use_of_this_mac_help")) {
                Text(
                    status ?: "", color = StarColors.textDisabled, fontSize = 10.sp, minLines = 2, maxLines = 2,
                    overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                    textAlign = androidx.compose.ui.text.style.TextAlign.End, modifier = Modifier.width(statusWidth),
                )
            }
        } else if (status != null) {
            Text(status, color = StarColors.textDisabled, fontSize = 10.sp)
        }
    }
}

/**
 * The alignment charts the run is producing (macOS `ProcessingModalPanel`'s alignment section): the star deviation chart, and the earth one
 * when earth alignment is on, filling in as frames align, with a "waiting" line in their place until the first result lands so the panel does
 * not jump. The checkbox hides them, which makes the panel shorter on a small window; it is kept in the preferences, since this screen is
 * rebuilt every time it is dismissed and brought back.
 */
@Composable
private fun AlignmentSection(app: AppViewModel, svm: SequenceViewModel, showInfo: () -> Unit) {
    var show by remember { mutableStateOf(app.prefs.showAlignmentInProcessingWindow) }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(localized("ui.alignment_2"), color = StarColors.white, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
            AlignmentInfoButton(showInfo)
            HoverTip(localized("ui.open_alignment_window_help")) {
                Text("↗", color = StarColors.textSecondary, fontSize = 14.sp, modifier = Modifier.padding(horizontal = 4.dp).clickable { app.openAlignmentWindow() })
            }
            Box(Modifier.weight(1f))
            HoverTip(localized("ui.show_alignment_results_help")) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(checked = show, onCheckedChange = { show = it; app.prefs.showAlignmentInProcessingWindow = it })
                    Text(localized("ui.show_alignment_results"), color = StarColors.textSecondary, fontSize = 11.sp)
                }
            }
        }
        if (show) AlignmentCharts(svm)
    }
}

@Composable
private fun AlignmentCharts(svm: SequenceViewModel) {
    val data by svm.alignment.collectAsState()
    val current by svm.currentIndex.collectAsState()
    val alignment = data
    if (alignment != null && alignment.hasStar) {
        Text(localized("ui.deviation_in_star_alignment"), color = StarColors.textSecondary, fontSize = 11.sp)
        DeviationChart(alignment.starPoints, svm.frameCount, current, svm::setCurrentIndex, chartHeight = 220.dp)
        if (alignment.allowEarth && alignment.hasEarth) {
            Text(localized("ui.deviation_in_earth_alignment"), color = StarColors.textSecondary, fontSize = 11.sp)
            DeviationChart(alignment.earthPoints, svm.frameCount, current, svm::setCurrentIndex, chartHeight = 220.dp)
        }
    } else {
        // Nothing has aligned yet. An empty chart reads as a failure rather than as a step that has not run, so say which it is.
        Box(Modifier.fillMaxWidth().height(220.dp), contentAlignment = Alignment.Center) {
            Text(localized("ui.waiting_for_alignment_data"), color = StarColors.textSecondary, fontSize = 13.sp)
        }
    }
}

/** Where the big gear sits in the 56 dp box and how fast it turns; the gui's `ProcessingRobot` holds the same numbers. */
internal object ProcessingRobotGeometry {
    const val BOX = 56
    const val HUB_X = 0.698f
    const val HUB_Y = 0.677f
    /** The gear's diameter in dp (0.514 of the box, rounded as a fitted art size is). */
    const val GEAR_SIZE = 29
    const val MILLIS_PER_TURN = 4000

    /** How often the gear's angle is stepped, in milliseconds. */
    const val GEAR_TICK_MS = 100L

    /** The gear's angle in degrees [millis] after the window opened: one linear turn per [MILLIS_PER_TURN]. */
    fun gearAngle(millis: Long): Float = (millis % MILLIS_PER_TURN) * 360f / MILLIS_PER_TURN
}

/**
 * The Processing heading's robot in a fixed 56 dp box: the body, and the big gear turning once every 4 s around its hub
 * as it sits in art_process. Compose Desktop cannot read a Reduce Motion setting, so the gear always turns (the gui shows
 * the still robot under Reduce Motion). The angle is read only inside graphicsLayer, so a turn redraws this box alone.
 * The transition lives in the composition, so it stops when the window closes.
 */
@Composable
internal fun ProcessingRobot(angle: () -> Float = rememberGearAngle()) {
    val g = ProcessingRobotGeometry
    Box(Modifier.size(g.BOX.dp)) {
        ArtImage(StarArt.ART_PROCESS_BODY)
        ArtImage(
            StarArt.ART_PROCESS_GEAR, fitting = g.GEAR_SIZE,
            modifier = Modifier
                .offset((g.BOX * g.HUB_X - g.GEAR_SIZE / 2f).dp, (g.BOX * g.HUB_Y - g.GEAR_SIZE / 2f).dp)
                .graphicsLayer { rotationZ = angle() },
        )
    }
}

@Composable
internal fun rememberGearAngle(): () -> Float {
    // Reduce Motion: a still gear, and no infinite transition to keep the test clock from going idle.
    if (com.star.desktop.ui.components.LocalReduceMotion.current) return { 0f }
    // A hidden or minimized window turns no gear: an endless transition keeps Compose's frame clock (and the software Skia renderer) drawing
    // the modal back to back for nobody to see (BUG-006).
    if (!LocalWindowShowing.current) return { 0f }
    // Not an infinite transition: that asks for a frame on every vsync, and a software Skia renderer then redraws the modal back to back
    // (BUG-006). A tick every GEAR_TICK_MS sets the angle, so the frame clock has no work between ticks.
    var angle by remember { mutableFloatStateOf(0f) }
    LaunchedEffect(Unit) {
        var elapsed = 0L
        while (true) {
            delay(ProcessingRobotGeometry.GEAR_TICK_MS)
            elapsed += ProcessingRobotGeometry.GEAR_TICK_MS
            angle = ProcessingRobotGeometry.gearAngle(elapsed)
        }
    }
    return { angle }
}


/** The least time, in milliseconds, a picture stays in the heading's thumbnail before a newer frame replaces it. */
const val PROCESSING_THUMBNAIL_MIN_SWAP_MS = 2000L

/**
 * The modal's header: the robot with its turning gear, what the run is doing (the status line while there is one, else how many frames are
 * done), the newest finished frame's [thumbnail], and the control for how much of the machine the run may use ([resources]), which takes
 * effect on the run as it goes.
 */
@Composable
internal fun ProcessingHeader(frameStatus: String, overall: String?, headline: String?, thumbnail: @Composable () -> Unit, resources: @Composable () -> Unit) {
    // Top-aligned, so the thumbnail does not move when the text on either side of it grows or shrinks a line.
    Row(Modifier.fillMaxWidth().padding(20.dp), verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        ProcessingRobot()
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(localized("ui.processing_frames"), color = StarColors.white, fontSize = 18.sp)
            Text(frameStatus, color = StarColors.textSecondary, fontSize = 12.sp)
            if (overall != null) Text(overall, color = StarColors.white, fontWeight = FontWeight.SemiBold, fontSize = 12.sp, modifier = Modifier.testTag("processing.overall"))
            if (headline != null) Text(headline, color = StarColors.white.copy(alpha = 0.85f), fontSize = 12.sp, modifier = Modifier.testTag("processing.headline"))
        }
        thumbnail()
        resources()
    }
}

/**
 * Which picture the heading's thumbnail shows (macOS `ProcessingThumbnailSwap`). A new frame's picture is loaded first and only then replaces
 * the one on screen, so the box never goes empty between two frames. A new picture replaces the shown one at most every [minSwapMillis].
 */
internal class ThumbnailSwap<T : Any>(
    private val minSwapMillis: Long = PROCESSING_THUMBNAIL_MIN_SWAP_MS,
    private val retryMillis: Long = 2000L,
    private val now: () -> Long = System::currentTimeMillis,
    private val load: suspend (Int) -> T?,
) {
    /** The picture on screen; null only until the first one has loaded. */
    var shown by mutableStateOf<T?>(null)
        private set
    private var lastSwap = 0L

    /**
     * Shows the newest frame [wanted] names, one load at a time; a null keeps what is on screen. A load is not cut short by a newer frame
     * (frames finishing faster than they load would otherwise never be shown): the newest one waiting is loaded next. A picture that will
     * not load (its file may not be written yet) is tried a few times, while nothing newer is wanted.
     */
    suspend fun follow(wanted: Flow<Int?>) {
        var latest: Int? = null
        wanted.onEach { latest = it }.conflate().collect { index ->
            if (index == null) return@collect
            if (shown != null) {
                val wait = minSwapMillis - (now() - lastSwap)
                if (wait > 0) delay(wait)
            }
            // A newer frame arrived during the wait: it is next in line.
            val newest = latest
            if (newest != null && newest != index) return@collect
            for (attempt in 1..ATTEMPTS) {
                val picture = load(index)
                if (picture != null) {
                    shown = picture
                    lastSwap = now()
                    break
                }
                if (attempt == ATTEMPTS || latest != index) break
                delay(retryMillis)
            }
        }
    }

    companion object {
        const val ATTEMPTS = 5
    }
}

/** The heading's 96 x 64 box, aspect fit with 4 dp corners; always there, empty until there is a [bitmap], so nothing beside it moves. */
@Composable
internal fun ProcessingThumbnailBox(bitmap: ImageBitmap?, onClick: (() -> Unit)? = null) {
    val click = if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier
    Box(Modifier.size(96.dp, 64.dp).clip(RoundedCornerShape(4.dp)).then(click).testTag("processing.thumbnail")) {
        bitmap?.let {
            if (com.star.desktop.ui.components.plainPictures()) com.star.desktop.ui.components.PlainArtSpacer(Modifier.fillMaxSize())
            else Image(it, contentDescription = null, contentScale = ContentScale.Fit, modifier = Modifier.fillMaxSize())
        }
    }
}

/** Whether the window the screen is in can be seen; false while it is minimized or hidden. Provided in `Main.kt`. */
val LocalWindowShowing = compositionLocalOf { true }

const val FLIPBOOK_FRAMES_PER_SECOND = 12
/** The least time, in milliseconds, between two loads of the flipbook's pictures. */
const val FLIPBOOK_LOAD_INTERVAL_MS = 250L
/** The box a flipbook picture is decoded to fit: the 96 x 64 dp thumbnail at 2x. */
private const val FLIPBOOK_PIXEL_WIDTH = 192
private const val FLIPBOOK_PIXEL_HEIGHT = 128

/**
 * A loop over the pictures of the longest run of finished frames, which grows as frames finish (macOS `ProcessingFlipbook`). Pictures are
 * loaded one at a time, at most every [loadIntervalMillis], and no more than [FLIPBOOK_CAPACITY] are held. All of it runs on the caller's
 * dispatcher; [load] moves its own work off it.
 */
internal class Flipbook<T : Any>(
    private val loadIntervalMillis: Long = FLIPBOOK_LOAD_INTERVAL_MS,
    private val retryMillis: Long = 2000L,
    private val frameMillis: Long = 1000L / FLIPBOOK_FRAMES_PER_SECOND,
    private val now: () -> Long = System::currentTimeMillis,
    private val load: suspend (Int) -> T?,
) {
    /** The loop's current picture; null until two have loaded, since one picture is no loop. */
    var shown by mutableStateOf<T?>(null)
        private set

    private class Failure(val count: Int, val at: Long)

    private var segment = emptyList<Int>()
    private val pictures = HashMap<Int, T>()
    private val failures = HashMap<Int, Failure>()
    private var current: Int? = null

    /** How many pictures are held. */
    val loadedCount: Int get() = pictures.size

    /** The frames to loop, ascending. The pictures of those that left are dropped. */
    fun setSegment(frames: List<Int>) {
        segment = frames.takeLast(FLIPBOOK_CAPACITY)
        val wanted = segment.toHashSet()
        pictures.keys.retainAll(wanted)
        failures.keys.retainAll(wanted)
        if (current !in wanted) current = null
        publish()
    }

    /** Loads the first picture of the segment that is missing and due; false when none is. */
    suspend fun loadNext(): Boolean {
        val time = now()
        val frame = segment.firstOrNull { frame ->
            val failed = failures[frame]
            frame !in pictures && (failed == null || (failed.count < ATTEMPTS && time - failed.at >= retryMillis))
        } ?: return false
        val picture = load(frame)
        // It may have left the segment while it was loading.
        if (frame !in segment) return true
        if (picture != null) {
            pictures[frame] = picture
            failures.remove(frame)
            publish()
        } else {
            failures[frame] = Failure((failures[frame]?.count ?: 0) + 1, now())
        }
        return true
    }

    /** Moves on to the next loaded picture, in frame order, wrapping. */
    fun advance() {
        if (pictures.size < 2) return
        val loaded = segment.filter { it in pictures }
        current = loaded[(loaded.indexOf(current) + 1) % loaded.size]
        publish()
    }

    private fun publish() {
        if (pictures.size < 2) {
            shown = null
            return
        }
        if (current !in pictures) current = segment.firstOrNull { it in pictures }
        shown = current?.let { pictures[it] }
    }

    /** Loads and plays until cancelled; does nothing unless [playing]. */
    suspend fun run(playing: Boolean) {
        if (!playing) return
        coroutineScope {
            launch {
                while (true) {
                    loadNext()
                    delay(loadIntervalMillis)
                }
            }
            launch {
                while (true) {
                    delay(frameMillis)
                    advance()
                }
            }
        }
    }

    companion object {
        const val ATTEMPTS = 5
    }
}

/** One low-priority thread for the flipbook's decoding, so it takes at most one core, and only a spare one. */
private val flipbookDecoder by lazy {
    java.util.concurrent.Executors.newSingleThreadExecutor { task ->
        Thread(task, "flipbook-decode").apply {
            isDaemon = true
            priority = Thread.MIN_PRIORITY
        }
    }.asCoroutineDispatcher()
}

/**
 * [bytes], an encoded picture, decoded to fit 192 x 128; null when it cannot be read. A JPEG is decoded at the smallest eighth of its size
 * that still covers that (libjpeg's scaled decode, which averages rather than skips pixels, so stars do not flicker), about a third of the
 * time of a full decode.
 */
internal fun decodeFlipbookPicture(bytes: ByteArray): ImageBitmap? {
    val opened = ArrayList<AutoCloseable>()
    fun <C : AutoCloseable> C.closedAfter(): C = also { opened += it }
    return try {
        val data = org.jetbrains.skia.Data.makeFromBytes(bytes).closedAfter()
        val codec = org.jetbrains.skia.Codec.makeFromData(data).closedAfter()
        val scale = minOf(1f, FLIPBOOK_PIXEL_WIDTH.toFloat() / codec.width, FLIPBOOK_PIXEL_HEIGHT.toFloat() / codec.height)
        val width = (codec.width * scale).toInt().coerceAtLeast(1)
        val height = (codec.height * scale).toInt().coerceAtLeast(1)
        val source = if (codec.encodedImageFormat == org.jetbrains.skia.EncodedImageFormat.JPEG) {
            val eighths = (1..8).first { (codec.width * it + 7) / 8 >= width && (codec.height * it + 7) / 8 >= height }
            val decoded = org.jetbrains.skia.Bitmap().closedAfter()
            decoded.allocPixels(org.jetbrains.skia.ImageInfo.makeN32Premul((codec.width * eighths + 7) / 8, (codec.height * eighths + 7) / 8))
            codec.readPixels(decoded)
            decoded.setImmutable()
            org.jetbrains.skia.Image.makeFromBitmap(decoded).closedAfter()
        } else {
            org.jetbrains.skia.Image.makeFromEncoded(bytes).closedAfter()
        }
        // Not closed: the picture handed back draws from it.
        val small = org.jetbrains.skia.Bitmap()
        small.allocPixels(org.jetbrains.skia.ImageInfo.makeN32Premul(width, height))
        val canvas = org.jetbrains.skia.Canvas(small).closedAfter()
        canvas.drawImageRect(
            source,
            org.jetbrains.skia.Rect.makeWH(source.width.toFloat(), source.height.toFloat()),
            org.jetbrains.skia.Rect.makeWH(width.toFloat(), height.toFloat()),
            org.jetbrains.skia.FilterMipmap(org.jetbrains.skia.FilterMode.LINEAR, org.jetbrains.skia.MipmapMode.LINEAR),
            null,
            true,
        )
        small.setImmutable()
        small.asComposeImageBitmap()
    } catch (e: Exception) {
        Log.w("ProcessingModal") { "flipbook picture: ${e.message}" }
        null
    } finally {
        opened.asReversed().forEach { it.close() }
    }
}

/** [load], with a failure other than cancellation logged and given as null. */
private suspend fun <T> loadOrNull(frame: Int, load: suspend () -> T?): T? = try {
    load()
} catch (e: CancellationException) {
    throw e
} catch (e: Exception) {
    Log.w("ProcessingModal") { "thumbnail of frame $frame: ${e.message}" }
    null
}

/** The newest finished frame's processed preview, as the sequence view shows it. */
private fun newestPictureLoader(svm: SequenceViewModel): suspend (Int) -> ImageBitmap? =
    newestPictureLoader { frame, thumbnail -> svm.loadThumb(frame, com.star.proto.FrameViewMode.VIEW_PROCESSED, thumbnail) }

/**
 * The thumbnail-size preview first, so Skia's software rasteriser never downsamples a 12 MP bitmap into the 96x64 dp box (ticket #1606:
 * a Windows CI draw wedged in `drawPicture`); the full preview when the daemon has no thumbnail. [load] gets (frame, thumbnail).
 */
internal fun newestPictureLoader(load: suspend (Int, Boolean) -> ImageBitmap?): suspend (Int) -> ImageBitmap? = { frame ->
    (load(frame, true) ?: load(frame, false))?.let { fitToFlipbookBox(it) }?.also { ProcessingThumbnailDebug.lastSize = "${it.width}x${it.height}" }
}

/** [picture] itself when it already fits the 192 x 128 box, else a mipmapped copy that does (ticket #1631: no big bitmap into a 96x64 dp box). */
internal fun fitToFlipbookBox(picture: ImageBitmap): ImageBitmap {
    val scale = minOf(1f, FLIPBOOK_PIXEL_WIDTH.toFloat() / picture.width, FLIPBOOK_PIXEL_HEIGHT.toFloat() / picture.height)
    if (scale >= 1f) return picture
    return try {
        val width = (picture.width * scale).toInt().coerceAtLeast(1)
        val height = (picture.height * scale).toInt().coerceAtLeast(1)
        val source = org.jetbrains.skia.Image.makeFromBitmap(picture.asSkiaBitmap())
        val small = org.jetbrains.skia.Bitmap()
        small.allocPixels(org.jetbrains.skia.ImageInfo.makeN32Premul(width, height))
        org.jetbrains.skia.Canvas(small).use { canvas ->
            canvas.drawImageRect(
                source,
                org.jetbrains.skia.Rect.makeWH(source.width.toFloat(), source.height.toFloat()),
                org.jetbrains.skia.Rect.makeWH(width.toFloat(), height.toFloat()),
                org.jetbrains.skia.FilterMipmap(org.jetbrains.skia.FilterMode.LINEAR, org.jetbrains.skia.MipmapMode.LINEAR),
                null,
                true,
            )
        }
        source.close()
        small.setImmutable()
        small.asComposeImageBitmap()
    } catch (e: Exception) {
        Log.w("ProcessingModal") { "thumbnail downscale: ${e.message}" }
        picture
    }
}

/** The size of the newest-frame thumbnail last loaded; the Gherkin harness prints it when a render wedges. */
object ProcessingThumbnailDebug {
    @Volatile var lastSize: String = "none"
}

/** A processed preview decoded small for the flipbook; not through the view model's image cache, which keeps full-size pictures. */
private fun flipbookPictureLoader(svm: SequenceViewModel): suspend (Int) -> ImageBitmap? = { frame ->
    svm.previewRefPath(frame, com.star.proto.FrameViewMode.VIEW_PROCESSED)?.let { path ->
        withContext(flipbookDecoder) { decodeFlipbookPicture(java.io.File(path).readBytes()) }
    }
}

@Composable
private fun ProcessingFrameThumbnail(svm: SequenceViewModel, newest: Int?, run: List<Int>) {
    val showsFlipbook by svm.showsFlipbook.collectAsState()
    val loadNewest = remember(svm) { newestPictureLoader(svm) }
    val loadSmall = remember(svm) { flipbookPictureLoader(svm) }
    ProcessingFrameThumbnail(newest, run, showsFlipbook, svm::toggleFlipbook, loadNewest, loadSmall)
}

/**
 * The newest finished frame's processed picture ([newest], null while none is complete), swapped for a newer one at most every two seconds,
 * or, with [showsFlipbook], a loop over the frames of [run] once two of them are loaded. A click switches between the two. Nothing is loaded
 * or played while the window is out of sight.
 */
@Composable
internal fun ProcessingFrameThumbnail(
    newest: Int?, run: List<Int>, showsFlipbookWanted: Boolean, onToggle: () -> Unit,
    loadNewest: suspend (Int) -> ImageBitmap?, loadSmall: suspend (Int) -> ImageBitmap?,
) {
    // Reduce Motion (the test host sets it): no 12 fps flipbook redrawing the modal and the scene under its scrim; the newest frame shows.
    val showsFlipbook = showsFlipbookWanted && !com.star.desktop.ui.components.LocalReduceMotion.current
    val showing = LocalWindowShowing.current
    val wanted by rememberUpdatedState(if (showing) newest else null)
    val swap = remember(loadNewest) { ThumbnailSwap { frame -> loadOrNull(frame) { loadNewest(frame) } } }
    val flipbook = remember(loadSmall) { Flipbook { frame -> loadOrNull(frame) { loadSmall(frame) } } }
    LaunchedEffect(swap, showing) { if (showing) swap.follow(snapshotFlow { wanted }) }
    LaunchedEffect(flipbook, run) { flipbook.setSegment(run) }
    // Not restarted as the run grows: frames finishing faster than they load would starve it.
    LaunchedEffect(flipbook, showsFlipbook && showing) { flipbook.run(showsFlipbook && showing) }
    HoverTip(localized("ui.processing_thumbnail_help")) {
        ProcessingThumbnailBox((if (showsFlipbook) flipbook.shown else null) ?: swap.shown, onToggle)
    }
}
