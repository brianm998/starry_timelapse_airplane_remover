package com.star.desktop.domain

import com.star.desktop.domain.ResumedRun.RenderEnd
import com.star.proto.Config
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * S2 and S3 of the parity plan: after Restart Now (or an engine restart that carries a run on) the "where this sequence left off" panel
 * stayed up over the run, and the run ended without the "render a video?" question. The gui's `restartProcessing` has neither fault.
 * `AppViewModel` cannot be built without an engine, so this pins the two rules and that it uses them.
 */
class ResumedRunTest {
    @Test fun aResumedRunEndsWithTheQuestionUnlessThePromptsAreOff() {
        assertTrue(ResumedRun.asksAboutRenderingAtTheEnd(skipRenderPrompts = false))
        assertFalse(ResumedRun.asksAboutRenderingAtTheEnd(skipRenderPrompts = true))
    }

    @Test fun theProgressPanelIsForASequenceOpenedToLookAt() {
        assertTrue(ResumedRun.showsProgressPanel(resuming = false))
        assertFalse(ResumedRun.showsProgressPanel(resuming = true))
    }

    @Test fun finishingFromThePanelFollowsTheStoredAnswer() {
        for (skip in listOf(false, true)) {
            assertEquals(RenderEnd(render = true, ask = false), ResumedRun.finishingEnd(true, skip), "a yes renders, and is not a prompt")
            assertEquals(RenderEnd(render = false, ask = false), ResumedRun.finishingEnd(false, skip), "a no asks nothing")
        }
        assertEquals(RenderEnd(render = false, ask = true), ResumedRun.finishingEnd(null, skipRenderPrompts = false))
        assertEquals(RenderEnd(render = false, ask = false), ResumedRun.finishingEnd(null, skipRenderPrompts = true))
    }

    @Test fun theBoxIsTickedOnlyForAStoredYes() {
        val never = Config.getDefaultInstance()
        val no = Config.newBuilder().setRenderVideoAfterProcessing(false).build()
        val yes = Config.newBuilder().setRenderVideoAfterProcessing(true).build()
        assertNull(ResumedRun.storedAnswer(null))
        assertNull(ResumedRun.storedAnswer(never))
        assertEquals(false, ResumedRun.storedAnswer(no))
        assertEquals(true, ResumedRun.storedAnswer(yes))
        assertFalse(ResumedRun.rendersWhenFinished(null))
        assertFalse(ResumedRun.rendersWhenFinished(never))
        assertFalse(ResumedRun.rendersWhenFinished(no))
        assertTrue(ResumedRun.rendersWhenFinished(yes))
    }

    @Test fun finishingFromThePanelRaisesNoPromptFirst() {
        val source = listOf(File("src/main/kotlin/com/star/desktop/ui/app/AppViewModel.kt"), File("star-desktop/src/main/kotlin/com/star/desktop/ui/app/AppViewModel.kt"))
            .first { it.isFile }.readText()
        val finish = source.substringAfter("fun finishProcessingOpenedSequence() {").substringBefore("\n    }\n")
        assertFalse("requestProcessAll()" in finish || "preRenderFlow" in finish, "the render question is asked again")
        val joined = finish.indexOf("ticking?.join()")
        val end = finish.indexOf("ResumedRun.finishingEnd(")
        val armed = finish.indexOf("armRenderQuestion(render = end.render, ask = end.ask, settings = com.star.desktop.ui.dialogs.storedVideoSettings(info))")
        val started = finish.indexOf("sequence.processAll()")
        assertTrue(joined >= 0 && end > joined && armed > end && started > armed, "not the tick, the answer, arm, start: $finish")
    }

    @Test fun theViewModelAsksBothOfThem() {
        val source = listOf(File("src/main/kotlin/com/star/desktop/ui/app/AppViewModel.kt"), File("star-desktop/src/main/kotlin/com/star/desktop/ui/app/AppViewModel.kt"))
            .first { it.isFile }.readText()
        val resume = source.substringAfter("private fun resumeProcessing()").substringBefore("\n    }\n")
        assertTrue("ResumedRun.asksAboutRenderingAtTheEnd(prefs.skipRenderPromptAfterProcessing)" in resume, "the resume clears the question again")
        assertEquals(2, Regex("ResumedRun\\.showsProgressPanel\\(").findAll(source).count(), "the open that carries on, and the engine restart that does")
        assertTrue("showProgress = com.star.desktop.domain.ResumedRun.showsProgressPanel(resuming = afterOpen != null)" in source)
        assertTrue("showProgress = com.star.desktop.domain.ResumedRun.showsProgressPanel(resuming = wasProcessing)" in source)
    }
}
