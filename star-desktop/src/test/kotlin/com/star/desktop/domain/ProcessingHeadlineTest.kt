package com.star.desktop.domain

import com.star.desktop.i18n.Strings
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ProcessingHeadlineTest {
    @BeforeTest fun english() = Strings.setOverride("en")
    @AfterTest fun systemLanguage() = Strings.setOverride(null)

    private fun step(type: String, queued: Int = 0, running: Int = 0, done: Int = 0) = StepRow(type, queued, running, done, 0)

    @Test fun everyStepHasAnActivitySentence() {
        for (type in listOf("horizon", "mergedHorizon", "starKeypoints", "earthKeypoints", "starHomography", "earthHomography", "alignmentValidation", "horizonConsensus", "outliers", "merge")) {
            assertTrue(ProcessingHeadline.activity(type).let { it.isNotEmpty() && !it.startsWith("ui.") }, type)
        }
    }

    @Test fun rateNeedsOperationsAndTime() {
        val tracker = StepRateTracker()
        tracker.observe(listOf(step("merge", queued = 8, running = 2)), 0)
        val later = step("merge", queued = 6, running = 2, done = 2)
        tracker.observe(listOf(later), 1000)
        assertNull(tracker.secondsRemaining(later))
        val end = step("merge", queued = 4, running = 2, done = 4)
        tracker.observe(listOf(end), 8000)
        assertEquals(12.0, assertNotNull(tracker.secondsRemaining(end)), 0.001)
    }
}
