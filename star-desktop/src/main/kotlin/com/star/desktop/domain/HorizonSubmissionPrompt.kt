package com.star.desktop.domain

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import com.star.desktop.data.HorizonSubmissionRepository
import com.star.desktop.util.Log
import com.star.proto.HorizonSubmissionOptions
import com.star.proto.HorizonSubmissionPrecision
import com.star.proto.HorizonSubmissionProgressEvent
import com.star.proto.HorizonUploadState
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.takeWhile
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlin.math.abs

// The offer to send a corrected horizon: when it is made, what the dialog holds, what Send passes on, and the uploads that follow.
// The macOS app's `HorizonSubmissionPrompt.swift` and `HorizonSubmissionUploads.swift` do the same, and both are checked against
// `gherkin/ui/vectors/horizonSubmission.json`.

object HorizonSubmissionPrompt {
    /** The mean distance between the saved and the automatic line, as a fraction of the height, that must be exceeded. */
    const val CORRECTION_THRESHOLD = 0.01

    /** The scene tags, in the order they are shown and sent. */
    val tags = listOf(
        "trees_near", "trees_far", "mountains", "snow", "moon", "clouds", "lit_foreground", "dark_foreground", "water", "city_lights",
    )
    val extraFrameChoices = listOf(1, 8, 24, 48)
    const val DEFAULT_EXTRA_FRAMES = 1

    /** The grant sent with a submission: English whatever language the dialog is in. */
    const val LICENCE = "may be used to test and improve star; not published"

    /**
     * Whether [saved] differs materially from [automatic] (it picks the frame the dialog previews; it no longer gates the offer), both per column in a view [height] rows tall. A column with no horizon (-1)
     * counts as [height].
     */
    fun isCorrected(saved: List<Int>, automatic: List<Int>, height: Int): Boolean {
        if (height <= 0 || saved.isEmpty() || saved.size != automatic.size) return false
        fun y(value: Int) = if (value < 0) height else value
        val total = saved.indices.sumOf { abs(y(saved[it]) - y(automatic[it])).toLong() }
        return total.toDouble() / (saved.size.toLong() * height) > CORRECTION_THRESHOLD
    }

    /**
     * Whether a horizon is offered to the preference's gate ([HorizonSubmissionQuestion.offer]) at all: any explicit save is, whether or
     * not it differs from the automatic line, because a painting that agrees with detection is a test case too.
     */
    fun isOffered(relayConfigured: Boolean, hasSave: Boolean): Boolean = relayConfigured && hasSave

    fun sizeText(bytes: Long): String {
        if (bytes >= 1_000_000_000) {
            val tenths = (bytes + 50_000_000) / 100_000_000
            return "${tenths / 10}.${tenths % 10} GB"
        }
        if (bytes >= 1_000_000) return "${(bytes + 500_000) / 1_000_000} MB"
        return "${maxOf(1, (bytes + 500) / 1000)} KB"
    }
}

/** What would be sent. */
data class HorizonSubmissionEstimate(
    val bytes: Long,
    val frames: Int,
    /** The painted frames among them, those of earlier sessions included. */
    val paintedFrames: List<Int>,
)

/** One explicit save of the painter's: the saved line, per column of a view [width] by [height]. */
data class HorizonSave(val frameIndex: Int, val corrected: Boolean, val line: List<Int>, val width: Int, val height: Int)

/** What a dialog was raised for. */
data class HorizonSubmissionRequest(
    /** The frame and line the dialog shows. */
    val preview: HorizonSave,
    /** The frame the last save was made on, which *Back to painting* returns to. */
    val savedFrameIndex: Int,
    /** The startup flow's frames when the offer ended it; null from the ordinary painter. */
    val startupIndices: List<Int>?,
    /** The saves behind the offer, kept again if the user goes back to painting. */
    val saves: List<HorizonSave>,
)

/** The dialog's state. */
class HorizonSubmissionDialogModel(
    private val scope: CoroutineScope,
    val request: HorizonSubmissionRequest,
    /** Only a stationary sequence has frames to add. */
    val isStationary: Boolean,
    private val sessionId: String,
    private val repository: HorizonSubmissionRepository,
    private val loadPreview: suspend () -> ImageBitmap? = { null },
) {
    sealed interface Estimate {
        data object Estimating : Estimate
        data class Ready(val size: HorizonSubmissionEstimate) : Estimate
        data class Failed(val reason: String) : Estimate
    }

    /** Not chosen for the user: Send asks for it. */
    var precision by mutableStateOf<HorizonSubmissionPrecision?>(null)

    /** Send was pressed with no precision: the follow-up question is showing. */
    var askingPrecision by mutableStateOf(false)
        private set
    var tags by mutableStateOf(emptySet<String>())
        private set

    private var extras by mutableStateOf(HorizonSubmissionPrompt.DEFAULT_EXTRA_FRAMES)
    var extraFrames: Int
        get() = extras
        set(value) {
            if (value != extras) { extras = value; estimateSize() }
        }

    private var full by mutableStateOf(false)
    var fullResolution: Boolean
        get() = full
        set(value) {
            if (value != full) { full = value; estimateSize() }
        }

    var estimate by mutableStateOf<Estimate>(Estimate.Estimating)
        private set
    var preview by mutableStateOf<ImageBitmap?>(null)
        private set

    /** The painted frames of the last estimate that answered; kept while another is asked or fails. */
    private var paintedCount by mutableStateOf<Int?>(null)

    /**
     * How many horizons Send sends. A stationary sequence has one mask however many frames were painted; a moving one sends every
     * painted frame on disk, which only the estimate knows.
     */
    val horizonCount: Int
        get() = if (isStationary) 1 else paintedCount ?: request.saves.size

    private var estimating: Job? = null

    var onSend: (HorizonSubmissionOptions) -> Unit = {}
    var onNotNow: () -> Unit = {}
    var onBackToPainting: () -> Unit = {}

    /** Start what the dialog shows: the picture and the first estimate. */
    fun appear() {
        estimateSize()
        if (preview == null) scope.launch { preview = loadPreview() }
    }

    fun toggle(tag: String) {
        tags = if (tag in tags) tags - tag else tags + tag
    }

    val options: HorizonSubmissionOptions
        get() = HorizonSubmissionOptions.newBuilder()
            .setLicence(HorizonSubmissionPrompt.LICENCE)
            .setExtraFrames(if (isStationary) extraFrames else 0)
            .setFullResolutionExtras(isStationary && fullResolution)
            .setPrecision(precision ?: HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_UNSPECIFIED)
            .addAllTags(HorizonSubmissionPrompt.tags.filter { it in tags })
            .build()

    /** Ask again how big it would be, dropping the question still in flight. */
    fun estimateSize() {
        estimating?.cancel()
        estimate = Estimate.Estimating
        val asked = options
        estimating = scope.launch {
            estimate = try {
                Estimate.Ready(repository.estimate(sessionId, asked))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                Estimate.Failed(e.message ?: e.toString())
            }
            (estimate as? Estimate.Ready)?.let { paintedCount = it.size.paintedFrames.size }
        }
    }

    private fun close() { estimating?.cancel() }

    fun send() {
        if (precision == null) { askingPrecision = true; return }
        close()
        onSend(options)
    }

    /** Exact in the follow-up sends at once. */
    fun answerPrecisionExact() {
        precision = HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_EXACT
        askingPrecision = false
        send()
    }

    /** Approximate in the follow-up only selects it: the user sees the ground instruction, then presses Send again. */
    fun answerPrecisionApproximate() {
        precision = HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_APPROXIMATE
        askingPrecision = false
    }

    fun cancelPrecisionQuestion() { askingPrecision = false }

    fun notNow() { close(); onNotNow() }

    fun backToPainting() { close(); onBackToPainting() }
}

/** The painter's saves and the dialog they lead to. */
class HorizonSubmissionFlow(private val question: HorizonSubmissionQuestion) {
    var saves: List<HorizonSave> = emptyList()
        private set

    private val _dialog = MutableStateFlow<HorizonSubmissionDialogModel?>(null)
    val dialog: StateFlow<HorizonSubmissionDialogModel?> = _dialog.asStateFlow()

    /** Counts the sequences closed, so a question answered afterwards raises nothing for one that is gone. */
    private var closed = 0

    /** A newer save of a frame replaces the older one. */
    fun record(save: HorizonSave) {
        saves = saves.filter { it.frameIndex != save.frameIndex } + save
    }

    /** The painting was cancelled. */
    fun clear() { saves = emptyList() }

    /** The sequence was closed. */
    fun close() {
        closed++
        clear()
        _dialog.value = null
    }

    /**
     * The last save of a painting has been made: offer what was recorded, through the question. A stationary sequence has one horizon,
     * so only that last save counts; a moving one is offered if any frame was saved.
     */
    fun offer(
        savedFrameIndex: Int,
        isStationary: Boolean,
        startupIndices: List<Int>?,
        relayConfigured: Boolean,
        makeDialog: (HorizonSubmissionRequest) -> HorizonSubmissionDialogModel,
        send: (HorizonSubmissionOptions, Int) -> Unit,
        reopen: (HorizonSubmissionRequest) -> Unit,
    ) {
        val recorded = saves
        saves = emptyList()
        val candidates = if (isStationary) recorded.filter { it.frameIndex == savedFrameIndex } else recorded
        // The dialog previews the first save that differs from the automatic line, else the first save.
        val shown = candidates.firstOrNull { it.corrected } ?: candidates.firstOrNull()
        if (!HorizonSubmissionPrompt.isOffered(relayConfigured, shown != null) || shown == null) return
        val request = HorizonSubmissionRequest(shown, savedFrameIndex, startupIndices, recorded)
        val offeredFor = closed
        question.offer {
            if (offeredFor != closed) return@offer
            val model = makeDialog(request)
            model.onSend = { options -> _dialog.value = null; send(options, model.horizonCount) }
            model.onNotNow = { _dialog.value = null }
            model.onBackToPainting = {
                _dialog.value = null
                saves = request.saves
                reopen(request)
            }
            _dialog.value = model
        }
    }
}

/** The uploads of this run, as the indicator shows them. They belong to the app, not to a sequence: [scope] is the app's. */
class HorizonSubmissionUploads(private val scope: CoroutineScope, private val repository: HorizonSubmissionRepository) {
    sealed interface State {
        data object Preparing : State
        data class Uploading(val percent: Int) : State
        data object Waiting : State
        data object Finishing : State
        data class Done(val id: String) : State
        data class Failed(val reason: String, val retryable: Boolean) : State

        val isTerminal: Boolean get() = this is Done || this is Failed
    }

    data class Item(val key: Long, val uploadId: String?, val state: State, val horizonCount: Int = 1)

    private val _items = MutableStateFlow<List<Item>>(emptyList())
    val items: StateFlow<List<Item>> = _items.asStateFlow()

    private var keys = 0L

    /** Package and upload in the background. Returns at once. */
    fun submit(sessionId: String, options: HorizonSubmissionOptions, horizonCount: Int = 1): Job {
        val key = ++keys
        _items.update { it + Item(key, null, State.Preparing, horizonCount) }
        return scope.launch {
            val uploadId = try {
                repository.start(sessionId, options)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                Log.w("Horizon") { "could not package the horizon submission: ${e.message}" }
                set(key, State.Failed(e.message ?: e.toString(), retryable = false))
                return@launch
            }
            // The stream of every upload may have met this one first.
            _items.update { all ->
                all.filterNot { it.uploadId == uploadId && it.key != key }.map { if (it.key == key) it.copy(uploadId = uploadId) else it }
            }
            follow(uploadId) { event, state -> set(key, state, event.horizonCount) }
            // Ended with nothing to say: cancelled, or nothing in this run can move it.
            _items.update { all -> all.filterNot { it.key == key && !it.state.isTerminal } }
        }
    }

    /**
     * Carry on what an earlier run left unfinished, and show it; returns when nothing is active. An upload that had already finished is
     * not shown again.
     */
    suspend fun resume() {
        val adopted = mutableSetOf<Long>()
        follow("") { event, state ->
            val known = _items.value.filter { it.uploadId == event.uploadId }
            if (known.isNotEmpty()) {
                known.forEach { set(it.key, state, event.horizonCount) }
            } else if (!state.isTerminal) {
                val key = ++keys
                adopted += key
                _items.update { it + Item(key, event.uploadId, state, maxOf(1, event.horizonCount)) }
            }
        }
        _items.update { all -> all.filterNot { it.key in adopted && !it.state.isTerminal } }
    }

    /** Take a finished upload off the screen. */
    fun dismiss(key: Long) {
        _items.update { all -> all.filterNot { it.key == key && it.state.isTerminal } }
    }

    /** A [horizonCount] of 0 says nothing about it. */
    private fun set(key: Long, state: State, horizonCount: Int = 0) {
        _items.update { all ->
            all.map { if (it.key == key) it.copy(state = state, horizonCount = if (horizonCount > 0) horizonCount else it.horizonCount) else it }
        }
    }

    /** One upload's events (until it is cancelled) or, for an empty id, every upload's. A stream that fails just ends. */
    private suspend fun follow(uploadId: String, each: (HorizonSubmissionProgressEvent, State) -> Unit) {
        try {
            repository.progress(uploadId)
                .takeWhile { uploadId.isEmpty() || state(it) != null }
                .collect { event ->
                    val state = state(event)
                    if (state != null) each(event, state)
                    else _items.update { all -> all.filterNot { it.uploadId == event.uploadId && !it.state.isTerminal } }
                }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            Log.w("Horizon") { "lost the horizon upload progress: ${e.message}" }
        }
    }

    companion object {
        /** Null for a cancelled upload, which is not shown. */
        fun state(event: HorizonSubmissionProgressEvent): State? = when (event.state) {
            HorizonUploadState.HORIZON_UPLOAD_STATE_QUEUED, HorizonUploadState.HORIZON_UPLOAD_STATE_UPLOADING -> State.Uploading(
                if (event.bytesTotal > 0) (event.bytesSent * 100 / event.bytesTotal).toInt().coerceIn(0, 100) else 0,
            )
            HorizonUploadState.HORIZON_UPLOAD_STATE_WAITING -> State.Waiting
            HorizonUploadState.HORIZON_UPLOAD_STATE_COMPLETING -> State.Finishing
            HorizonUploadState.HORIZON_UPLOAD_STATE_COMPLETE -> State.Done(event.submissionId.ifEmpty { event.uploadId })
            HorizonUploadState.HORIZON_UPLOAD_STATE_FAILED ->
                State.Failed(event.errorMessage.ifEmpty { event.errorCode }, event.retryable)
            else -> null
        }
    }
}
