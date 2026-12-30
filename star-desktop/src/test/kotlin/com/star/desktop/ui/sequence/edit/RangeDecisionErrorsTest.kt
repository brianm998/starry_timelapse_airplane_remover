package com.star.desktop.ui.sequence.edit

import com.star.desktop.domain.MultiFrameRange
import kotlinx.coroutines.runBlocking
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** A decision over a range of which one frame fails: the frames the daemon changed are applied, and its error is shown. */
class RangeDecisionErrorsTest {
    private val daemon = FakeFrameDaemon().apply { releaseLabels.countDown() }

    @AfterTest fun tearDown() = daemon.close()

    @Test fun theChangedFramesAreAppliedAndTheFirstErrorShown() {
        val shown = CopyOnWriteArrayList<String>()
        val sequence = daemon.sequence(frameCount = 3, onError = { shown += it })
        val frames = (0..2).map(sequence::frameVMFor)
        daemon.failingAreaFrames = setOf(1)
        sequence.openMultiSelect(com.star.desktop.ui.sequence.SequenceViewModel.RectSelection(0f, 0f, 90f, 90f))

        runBlocking { sequence.applyMultiSelect(shouldRemove = true, overlapping = false, MultiFrameRange.ALL, n = 0).join() }

        assertEquals(1, frames[0].info.value?.numPositiveOutliers)
        assertEquals(1, frames[2].info.value?.numPositiveOutliers)
        assertTrue(shown.any { "unreadable 1" in it }, "shown: $shown")
    }
}
