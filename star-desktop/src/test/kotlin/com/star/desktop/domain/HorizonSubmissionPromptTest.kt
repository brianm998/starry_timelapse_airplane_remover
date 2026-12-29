package com.star.desktop.domain

import com.google.gson.JsonArray
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import com.star.desktop.data.AutomaticHorizon
import com.star.desktop.data.ExportRepository
import com.star.desktop.data.FrameRepository
import com.star.desktop.data.HorizonRepository
import com.star.desktop.data.HorizonSubmissionRepository
import com.star.desktop.data.ImageCache
import com.star.desktop.data.LocalPreferences
import com.star.desktop.data.OutlierRepository
import com.star.desktop.data.ProcessingRepository
import com.star.desktop.i18n.Strings
import com.star.desktop.i18n.localized
import com.star.desktop.ui.sequence.SequenceViewModel
import com.star.desktop.ui.sequence.edit.HorizonPaintState
import com.star.proto.HorizonSubmissionOptions
import com.star.proto.HorizonSubmissionPrecision
import com.star.proto.HorizonSubmissionProgressEvent
import com.star.proto.HorizonUploadState
import com.star.proto.SessionInfo
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.consumeAsFlow
import kotlinx.coroutines.launch
import java.io.File
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** A packager and uploader that answer when told to; nothing here reaches an engine, a queue or the network. */
internal class StubHorizonSubmissions : HorizonSubmissionRepository {
    val estimates = mutableListOf<HorizonSubmissionOptions>()
    val starts = mutableListOf<HorizonSubmissionOptions>()
    val followed = mutableListOf<String>()

    /** Packaging ends when this completes; it never does by itself. */
    var packaging = CompletableDeferred<String>()
    var estimateError: Throwable? = null

    /** The painted frames the estimate lists, as the packager finds them on disk. */
    var painted = listOf(0)
    private val streams = mutableMapOf<String, Channel<HorizonSubmissionProgressEvent>>()

    override suspend fun automatic(sessionId: String, frameIndex: Int, width: Int, height: Int) = AutomaticHorizon(null, true)

    override suspend fun estimate(sessionId: String, options: HorizonSubmissionOptions): HorizonSubmissionEstimate {
        estimates += options
        estimateError?.let { throw it }
        return HorizonSubmissionEstimate(1_000_000L * (1 + options.extraFrames), 1 + options.extraFrames, painted)
    }

    override suspend fun start(sessionId: String, options: HorizonSubmissionOptions): String {
        starts += options
        return packaging.await()
    }

    override fun progress(uploadId: String): Flow<HorizonSubmissionProgressEvent> {
        followed += uploadId
        return Channel<HorizonSubmissionProgressEvent>(Channel.UNLIMITED).also { streams[uploadId] = it }.consumeAsFlow()
    }

    fun send(
        stream: String, state: HorizonUploadState, id: String = stream, sent: Long = 0, total: Long = 0,
        submission: String = "", error: String = "", retryable: Boolean = false, horizons: Int = 0,
    ) {
        streams.getValue(stream).trySend(
            HorizonSubmissionProgressEvent.newBuilder().setUploadId(id).setState(state).setBytesSent(sent).setBytesTotal(total)
                .setSubmissionId(submission).setErrorMessage(error).setRetryable(retryable)
                .setHorizonCount(horizons).build(),
        )
    }

    fun end(stream: String) { streams.getValue(stream).close() }
}

/**
 * The offer to send a corrected horizon: the trigger and gate against `gherkin/ui/vectors/horizonSubmission.json` (the gui's
 * `HorizonSubmissionPromptTests` runs the same file), the dialog's choices, going back to painting, the background upload and what the
 * indicator is told. `user.home` is a temp directory, and every coroutine runs on the test's own thread.
 */
class HorizonSubmissionPromptTest {
    private lateinit var home: File
    private var savedHome: String? = null
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    private val stub = StubHorizonSubmissions()

    @BeforeTest fun redirectHome() {
        savedHome = System.getProperty("user.home")
        home = Files.createTempDirectory("star-horizon-prompt").toFile()
        System.setProperty("user.home", home.absolutePath)
    }

    @AfterTest fun restoreHome() {
        scope.cancel()
        savedHome?.let { System.setProperty("user.home", it) } ?: System.clearProperty("user.home")
        home.deleteRecursively()
        Strings.setOverride(null)
    }

    private val vector: JsonObject = JsonParser.parseString(
        listOf("../gherkin/ui/vectors/horizonSubmission.json", "gherkin/ui/vectors/horizonSubmission.json")
            .map(::File).first { it.exists() }.readText(),
    ).asJsonObject

    private fun question(preference: HorizonSubmissionPreference): HorizonSubmissionQuestion {
        val prefs = LocalPreferences()
        prefs.horizonSubmission = preference
        return HorizonSubmissionQuestion(prefs)
    }

    private fun save(frame: Int, corrected: Boolean) = HorizonSave(frame, corrected, listOf(10, 10), 2, 20)

    private val sent = mutableListOf<HorizonSubmissionOptions>()
    private val sentCounts = mutableListOf<Int>()
    private val reopened = mutableListOf<HorizonSubmissionRequest>()

    private fun offer(flow: HorizonSubmissionFlow, savedFrame: Int, stationary: Boolean = true, startup: List<Int>? = null, relay: Boolean = true) {
        flow.offer(
            savedFrame, stationary, startup, relay,
            makeDialog = { HorizonSubmissionDialogModel(scope, it, stationary, "s", stub) },
            send = { options, count -> sent += options; sentCounts += count }, reopen = { reopened += it },
        )
    }

    private fun dialog(stationary: Boolean = true): Pair<HorizonSubmissionFlow, HorizonSubmissionDialogModel> {
        val flow = HorizonSubmissionFlow(question(HorizonSubmissionPreference.ASK))
        flow.record(save(0, true))
        offer(flow, 0, stationary)
        return flow to assertNotNull(flow.dialog.value)
    }

    // ---- the trigger and the gate ----

    @Test fun theTriggerDoesWhatTheVectorSays() {
        val trigger = vector.getAsJsonObject("trigger")
        assertEquals(trigger["threshold"].asDouble, HorizonSubmissionPrompt.CORRECTION_THRESHOLD)
        fun line(array: JsonArray) = array.map { if (it.isJsonNull) -1 else it.asInt }
        for (case in trigger.getAsJsonArray("cases").map { it.asJsonObject }) {
            assertEquals(
                case["corrected"].asBoolean,
                HorizonSubmissionPrompt.isCorrected(line(case.getAsJsonArray("saved")), line(case.getAsJsonArray("automatic")), case["height"].asInt),
                case["name"].asString,
            )
        }
    }

    @Test fun theGateDoesWhatTheVectorSays() {
        for (case in vector.getAsJsonArray("promptGate").map { it.asJsonObject }) {
            val question = question(HorizonSubmissionPreference.valueOf(case["state"].asString.uppercase()))
            val flow = HorizonSubmissionFlow(question)
            flow.record(save(3, false))
            offer(flow, 3, relay = case["relay"].asBoolean)
            val did = if (question.showing.value) "question" else if (flow.dialog.value != null) "prompt" else "nothing"
            assertEquals(case["does"].asString, did, case.toString())
            assertEquals(emptyList(), flow.saves, "an offer takes the saves")
        }
    }

    @Test fun theQuestionComesFirstAndNothingIsRaisedForASequenceClosedMeanwhile() {
        val first = question(HorizonSubmissionPreference.UNSET)
        val flow = HorizonSubmissionFlow(first)
        flow.record(save(0, true))
        offer(flow, 0)
        assertNull(flow.dialog.value)
        first.answer(ask = true)
        assertNotNull(flow.dialog.value)

        val closedQuestion = question(HorizonSubmissionPreference.UNSET)
        val closed = HorizonSubmissionFlow(closedQuestion)
        closed.record(save(0, true))
        offer(closed, 0)
        closed.close()
        closedQuestion.answer(ask = true)
        assertNull(closed.dialog.value)
    }

    @Test fun aMovingSequenceOffersTheFirstCorrectedFrameAndAStationaryOneOnlyItsLastSave() {
        val flow = HorizonSubmissionFlow(question(HorizonSubmissionPreference.ASK))
        listOf(save(0, false), save(5, true), save(9, false)).forEach(flow::record)
        offer(flow, 9, stationary = false, startup = listOf(0, 5, 9))
        val model = assertNotNull(flow.dialog.value)
        assertEquals(5, model.request.preview.frameIndex)
        assertEquals(9, model.request.savedFrameIndex)

        val stationary = HorizonSubmissionFlow(question(HorizonSubmissionPreference.ASK))
        stationary.record(save(5, true))
        stationary.record(save(9, false))
        offer(stationary, 9)
        assertEquals(9, assertNotNull(stationary.dialog.value).request.preview.frameIndex, "only the last save counts, corrected or not")
    }

    @Test fun aNewerSaveOfAFrameReplacesTheOlderAndClearForgets() {
        val flow = HorizonSubmissionFlow(question(HorizonSubmissionPreference.ASK))
        flow.record(save(1, true))
        flow.record(save(1, false))
        assertEquals(listOf(false), flow.saves.map { it.corrected })
        flow.clear()
        assertEquals(emptyList(), flow.saves)
    }

    @Test fun theFirstFitIsWhatRefinementBeganWith() {
        val state = HorizonPaintState(40, 40)
        assertNull(state.firstFitHorizon())
        state.transitionToRefinement(List(40) { 20 })
        state.applyRefinedHorizon(List(40) { 30 }, (0 until 40).toList(), null, erasing = false)
        assertEquals(List(40) { 20 }, state.firstFitHorizon())
        state.startOver()
        assertNull(state.firstFitHorizon())
    }

    // ---- the dialog ----

    @Test fun theConstantsAndSizesAreTheVectors() {
        assertEquals(vector.getAsJsonArray("tags").map { it.asString }, HorizonSubmissionPrompt.tags)
        assertEquals(vector.getAsJsonArray("extraFrameChoices").map { it.asInt }, HorizonSubmissionPrompt.extraFrameChoices)
        assertEquals(vector["defaultExtraFrames"].asInt, HorizonSubmissionPrompt.DEFAULT_EXTRA_FRAMES)
        assertEquals(vector["licence"].asString, HorizonSubmissionPrompt.LICENCE)
        for (case in vector.getAsJsonArray("sizes").map { it.asJsonObject }) {
            assertEquals(case["text"].asString, HorizonSubmissionPrompt.sizeText(case["bytes"].asLong))
        }
    }

    @Test fun sendWithNoPrecisionAsksInsteadOfSending() {
        val (_, model) = dialog()
        assertNull(model.precision, "not chosen for the user")
        assertFalse(model.askingPrecision)
        model.send()
        assertTrue(model.askingPrecision)
        assertEquals(emptyList(), sent)
    }

    @Test fun answeringExactSendsOnceWithWhatWasChosen() {
        val (_, model) = dialog()
        model.toggle("snow")
        model.extraFrames = 8
        model.send()
        model.answerPrecisionExact()
        assertFalse(model.askingPrecision)
        val options = sent.single()
        assertEquals(HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_EXACT, options.precision)
        assertEquals(listOf("snow"), options.tagsList.toList())
        assertEquals(8, options.extraFrames)
    }

    @Test fun answeringApproximateSelectsItWithoutSendingThenSendSends() {
        val (_, model) = dialog()
        model.send()
        model.answerPrecisionApproximate()
        assertFalse(model.askingPrecision)
        assertEquals(HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_APPROXIMATE, model.precision)
        assertEquals(emptyList(), sent)
        model.send()
        assertEquals(HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_APPROXIMATE, sent.single().precision)
    }

    @Test fun cancellingTheQuestionLeavesEverythingAsItWas() {
        val (_, model) = dialog()
        var notNow = 0
        model.onNotNow = { notNow++ }
        model.send()
        model.cancelPrecisionQuestion()
        assertFalse(model.askingPrecision)
        assertNull(model.precision)
        assertEquals(emptyList(), sent)
        assertEquals(0, notNow)
    }

    @Test fun sendPassesExactlyWhatWasChosen() {
        val (flow, model) = dialog()

        model.precision = HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_APPROXIMATE
        listOf("city_lights", "trees_far", "snow", "snow").forEach(model::toggle)
        model.extraFrames = 24
        model.fullResolution = true
        model.send()
        val options = sent.single()
        assertEquals(HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_APPROXIMATE, options.precision)
        assertEquals(listOf("trees_far", "city_lights"), options.tagsList.toList())
        assertEquals(24, options.extraFrames)
        assertTrue(options.fullResolutionExtras)
        assertEquals("may be used to test and improve star; not published", options.licence)
        assertEquals("", options.notes)
        assertEquals("", options.sceneGroup)
        assertNull(flow.dialog.value)
    }

    @Test fun theEstimateIsAskedAgainWhenWhatItDependsOnChanges() {
        val (_, model) = dialog()
        model.appear()
        assertEquals(HorizonSubmissionDialogModel.Estimate.Ready(HorizonSubmissionEstimate(2_000_000, 2, listOf(0))), model.estimate)
        model.extraFrames = 8
        model.fullResolution = true
        assertEquals(listOf(1, 8, 8), stub.estimates.map { it.extraFrames })
        assertEquals(listOf(false, false, true), stub.estimates.map { it.fullResolutionExtras })
        stub.estimateError = IllegalStateException("nothing painted")
        model.extraFrames = 48
        assertEquals(HorizonSubmissionDialogModel.Estimate.Failed("nothing painted"), model.estimate)
    }

    @Test fun aMovingSequenceSendsNoExtras() {
        val (_, model) = dialog(stationary = false)
        model.extraFrames = 48
        model.fullResolution = true
        assertEquals(0, model.options.extraFrames)
        assertFalse(model.options.fullResolutionExtras)
    }

    // ---- how many horizons are sent ----

    @Test fun aMovingSequenceCountsEveryPaintedFrameThoseOfEarlierSessionsIncluded() {
        stub.painted = (0 until 13).toList()
        val flow = HorizonSubmissionFlow(question(HorizonSubmissionPreference.ASK))
        flow.record(save(0, true))
        flow.record(save(1, true))
        offer(flow, 1, stationary = false)
        val model = assertNotNull(flow.dialog.value)
        assertEquals(2, model.horizonCount, "the saves, until an estimate answers")
        model.appear()
        assertEquals(13, model.horizonCount)
        stub.estimateError = IllegalStateException("nope")
        model.estimateSize()
        assertEquals(13, model.horizonCount, "a failed estimate keeps the count")
        model.precision = HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_EXACT
        model.send()
        assertEquals(listOf(13), sentCounts)
    }

    @Test fun aStationarySequenceAndASingleFrameCountOne() {
        stub.painted = listOf(0, 1, 2)
        val (_, stationary) = dialog()
        stationary.appear()
        assertEquals(1, stationary.horizonCount)
        stub.painted = listOf(0)
        val (_, moving) = dialog(stationary = false)
        moving.appear()
        assertEquals(1, moving.horizonCount)
    }

    @Test fun aSubmittedAndAResumedUploadCarryTheirCounts() {
        val uploads = HorizonSubmissionUploads(scope, stub)
        uploads.submit("s", exact, 13)
        assertEquals(13, uploads.items.value.single().horizonCount)
        stub.packaging.complete("u1")
        stub.send("u1", HorizonUploadState.HORIZON_UPLOAD_STATE_WAITING)
        assertEquals(13, uploads.items.value.single().horizonCount, "an event that does not say keeps the count")

        val later = HorizonSubmissionUploads(scope, stub)
        scope.launch { later.resume() }
        stub.send("", HorizonUploadState.HORIZON_UPLOAD_STATE_UPLOADING, id = "left", sent = 1, total = 4, horizons = 5)
        assertEquals(5, later.items.value.single().horizonCount)
        stub.send("", HorizonUploadState.HORIZON_UPLOAD_STATE_COMPLETE, id = "left", submission = "s9", horizons = 5)
        assertEquals(5, later.items.value.single().horizonCount)
    }

    // ---- going back to painting ----

    private fun sequence(): SequenceViewModel {
        val info = SessionInfo.newBuilder().setSessionId("s").setFrameCount(6).setImageWidth(100).setImageHeight(100).build()
        return SequenceViewModel(
            scope, info, FrameRepository { null }, ProcessingRepository(scope) { null }, OutlierRepository { null },
            ImageCache(), ExportRepository { null }, HorizonRepository { null },
        )
    }

    @Test fun backToPaintingSendsNothingKeepsTheSavesAndTheSavedMask() {
        val mask = File(home, "reference.tiff").apply { writeText("the saved mask") }
        val flow = HorizonSubmissionFlow(question(HorizonSubmissionPreference.ASK))
        flow.record(save(2, true))
        offer(flow, 2, startup = listOf(2))
        assertNotNull(flow.dialog.value).backToPainting()
        assertNull(flow.dialog.value)
        assertEquals(listOf(2), reopened.single().startupIndices)
        assertEquals(listOf(2), flow.saves.map { it.frameIndex }, "still to be offered")
        assertEquals(emptyList(), sent)
        assertEquals(emptyList(), stub.starts)
        assertEquals("the saved mask", mask.readText())
    }

    @Test fun theStartupPainterComesBackAtItsLastFrame() {
        val vm = sequence()
        vm.beginStartupHorizon(listOf(1, 3, 5), 2)
        vm.endStartupHorizon()
        vm.setCurrentIndex(0)
        vm.backToHorizonPainting(5, listOf(1, 3, 5))
        assertTrue(vm.horizonPaintMode.value)
        assertTrue(vm.horizonPainterStartup.value)
        assertEquals(listOf(1, 3, 5), vm.startupHorizonIndices.value)
        assertEquals(2, vm.startupHorizonPosition.value)
        assertEquals(5, vm.currentIndex.value)
        assertEquals(InteractionMode.EDIT, vm.mode.value)
    }

    @Test fun theOrdinaryPainterIsReopenedOnTheSavedFrame() {
        val vm = sequence()
        vm.setMode(InteractionMode.SCRUB)
        vm.backToHorizonPainting(3, null)
        assertTrue(vm.horizonPaintMode.value)
        assertFalse(vm.horizonPainterStartup.value)
        assertEquals(3, vm.currentIndex.value)
        assertEquals(InteractionMode.EDIT, vm.mode.value)
        vm.backToHorizonPainting(3, null)
        assertTrue(vm.horizonPaintMode.value, "an open painter stays open")
    }

    // ---- the background upload ----

    private val exact = HorizonSubmissionOptions.newBuilder().setLicence("x")
        .setPrecision(HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_EXACT).build()

    @Test fun sendingDoesNotWaitAndTheIndicatorFollowsTheUploadToItsId() {
        val uploads = HorizonSubmissionUploads(scope, stub)
        val job = uploads.submit("s", exact)
        assertTrue(job.isActive, "the stub never finishes packaging, and submit has returned")
        assertEquals(listOf<HorizonSubmissionUploads.State>(HorizonSubmissionUploads.State.Preparing), uploads.items.value.map { it.state })
        val key = uploads.items.value.single().key

        stub.packaging.complete("u1")
        fun state() = uploads.items.value.single().state
        stub.send("u1", HorizonUploadState.HORIZON_UPLOAD_STATE_UPLOADING, sent = 25, total = 100)
        assertEquals(HorizonSubmissionUploads.State.Uploading(25), state())
        stub.send("u1", HorizonUploadState.HORIZON_UPLOAD_STATE_WAITING)
        assertEquals(HorizonSubmissionUploads.State.Waiting, state())
        uploads.dismiss(key)
        assertEquals(1, uploads.items.value.size, "only a finished one can be dismissed")
        stub.send("u1", HorizonUploadState.HORIZON_UPLOAD_STATE_COMPLETING)
        assertEquals(HorizonSubmissionUploads.State.Finishing, state())
        stub.send("u1", HorizonUploadState.HORIZON_UPLOAD_STATE_COMPLETE, submission = "abc123")
        stub.end("u1")
        assertEquals(HorizonSubmissionUploads.State.Done("abc123"), state())
        uploads.dismiss(key)
        assertEquals(emptyList(), uploads.items.value)
    }

    @Test fun failuresAreShownAndACancelledOrStrandedUploadIsNot() {
        val failing = HorizonSubmissionUploads(scope, stub)
        stub.packaging.completeExceptionally(IllegalStateException("nothing painted"))
        failing.submit("s", exact)
        assertEquals(HorizonSubmissionUploads.State.Failed("nothing painted", retryable = false), failing.items.value.single().state)

        stub.packaging = CompletableDeferred("u2")
        val uploads = HorizonSubmissionUploads(scope, stub)
        uploads.submit("s", exact)
        stub.send("u2", HorizonUploadState.HORIZON_UPLOAD_STATE_FAILED, error = "offline", retryable = true)
        assertEquals(HorizonSubmissionUploads.State.Failed("offline", retryable = true), uploads.items.value.single().state)

        for (end in listOf<() -> Unit>({ stub.send("u3", HorizonUploadState.HORIZON_UPLOAD_STATE_CANCELLED) }, { stub.end("u3") })) {
            stub.packaging = CompletableDeferred("u3")
            val other = HorizonSubmissionUploads(scope, stub)
            other.submit("s", exact)
            assertEquals(1, other.items.value.size)
            end()
            assertEquals(emptyList(), other.items.value)
        }
    }

    @Test fun onlyUnfinishedUploadsComeBack() {
        val uploads = HorizonSubmissionUploads(scope, stub)
        val resumed = scope.launch { uploads.resume() }
        stub.send("", HorizonUploadState.HORIZON_UPLOAD_STATE_COMPLETE, id = "old", submission = "o")
        stub.send("", HorizonUploadState.HORIZON_UPLOAD_STATE_FAILED, id = "older")
        assertEquals(emptyList(), uploads.items.value, "old finished uploads do not reappear")
        stub.send("", HorizonUploadState.HORIZON_UPLOAD_STATE_QUEUED, id = "left")
        stub.send("", HorizonUploadState.HORIZON_UPLOAD_STATE_COMPLETE, id = "left", submission = "s9")
        stub.end("")
        assertEquals(listOf<HorizonSubmissionUploads.State>(HorizonSubmissionUploads.State.Done("s9")), uploads.items.value.map { it.state })
        assertTrue(resumed.isCompleted)
    }

    // ---- the catalogue ----

    @Test fun everyStringIsInEveryLanguage() {
        val names = listOf(
            "title", "precision_question", "precision_needed.title", "precision_needed.message", "exact", "approximate", "ground_instruction", "back_to_painting", "tags", "extra_frames",
            "full_resolution", "estimating", "estimate", "estimate_failed", "licence", "send", "not_now",
            "title_many", "set_explanation", "precision_question_many", "send_many", "precision_needed.message_many",
        ) + HorizonSubmissionPrompt.tags.map { "tag.$it" } +
            listOf(
                "preparing", "uploading", "waiting", "finishing", "done", "failed", "retry_later", "copy",
                "preparing_many", "uploading_many", "done_many",
            ).map { "upload.$it" }
        val keys = names.map { "ui.horizon_submission.$it" }
        Strings.setOverride("en")
        val english = keys.map { localized(it) }
        for (language in Strings.languages) {
            Strings.setOverride(language.code)
            keys.zip(english).forEach { (key, plain) ->
                assertNotEquals(key, localized(key), "${language.code}: $key is missing")
                // French spells a few of the scene's words as English does
                if (language.code != "en" && ".tag." !in key) assertNotEquals(plain, localized(key), "${language.code}: $key is English")
                for (placeholder in listOf("{0}", "{1}")) if (placeholder in plain) assertContains(localized(key), placeholder)
            }
        }
    }
}
