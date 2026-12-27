package com.star.desktop.ui.sequence.edit

import com.star.desktop.ui.sequence.FrameViewModel
import com.star.proto.RemoveReason
import kotlinx.coroutines.runBlocking
import java.util.concurrent.CountDownLatch
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * The status line's counts changed as soon as the daemon answered Remove All, the groups' own decisions only two round trips later, so a
 * click made on "0 will keep" still found an undecided group: with Multi Choice on it flipped the group and opened no sheet.
 *
 * Every test holds the reload's group list back, so what is seen is what is there before it lands.
 */
class CountsMatchDecisionsTest {
    private val daemon = FakeFrameDaemon(groupCount = 2).apply { releaseLabels.countDown() }

    @AfterTest fun tearDown() = daemon.close()

    private fun loadedFrame(): FrameViewModel {
        val frame = daemon.sequence(frameCount = 1).frameVMFor(0)
        runBlocking { frame.ensureLoaded() }
        assertEquals(2, frame.groups.value.size)
        return frame
    }

    private fun await(what: String, condition: () -> Boolean) {
        val deadline = System.nanoTime() + 5_000_000_000
        while (!condition()) {
            assertTrue(System.nanoTime() < deadline, "timed out waiting for $what")
            Thread.sleep(5)
        }
    }

    /** Run [change], and return once the reload after it has asked for the groups, which it has not been given. */
    private fun upToTheReload(change: () -> Unit) {
        daemon.holdLists = CountDownLatch(1)
        val before = daemon.listRequests.get()
        change()
        await("the reload") { daemon.listRequests.get() > before }
    }

    private fun assertCountsMatch(frame: FrameViewModel) {
        val decisions = listOf(1, 2).map(frame::decisionFor)
        val info = frame.info.value!!
        assertEquals(
            decisions.count { it == RemoveReason.RR_USER_REMOVE } to decisions.count { it == RemoveReason.RR_USER_KEEP },
            info.numPositiveOutliers to info.numNegativeOutliers,
            "(will remove, will keep) of the groups' decisions $decisions and of the counts",
        )
    }

    @Test fun removeAllDecidesTheGroupsAsItCountsThem() {
        val frame = loadedFrame()
        upToTheReload { frame.removeAll() }
        assertEquals(2, frame.info.value!!.numPositiveOutliers)
        assertCountsMatch(frame)
    }

    @Test fun clearUndecidedLeavesADecidedGroupAlone() {
        daemon.decide(0, 2, RemoveReason.RR_USER_REMOVE)
        val frame = loadedFrame()
        upToTheReload { frame.clearUndecided() }
        assertEquals(RemoveReason.RR_USER_KEEP, frame.decisionFor(1))
        assertEquals(RemoveReason.RR_USER_REMOVE, frame.decisionFor(2))
        assertCountsMatch(frame)
    }

    @Test fun aClickMadeWhileRemoveAllIsInFlightStands() {
        val frame = loadedFrame()
        val answer = CountDownLatch(1)
        daemon.holdSetAll = answer
        upToTheReload {
            frame.removeAll()
            frame.setDecision(1, RemoveReason.RR_USER_KEEP)
            await("the click's answer") { frame.info.value!!.numNegativeOutliers == 1 }
            answer.countDown()
        }
        assertEquals(RemoveReason.RR_USER_KEEP, frame.decisionFor(1), "the click is not undone")
        assertEquals(RemoveReason.RR_USER_REMOVE, frame.decisionFor(2), "the other group is removed")
    }

    @Test fun aReloadCountsAndDecidesTogether() {
        val frame = loadedFrame()
        daemon.decide(0, 1, RemoveReason.RR_USER_KEEP)
        upToTheReload { val _ = frame.load(force = true) }
        assertCountsMatch(frame)
        daemon.holdLists!!.countDown()
        await("the reload's counts") { frame.info.value!!.numNegativeOutliers == 1 }
        assertCountsMatch(frame)
    }

    @Test fun aBoxDecidesTheGroupsAsItCountsThem() {
        val frame = loadedFrame()
        upToTheReload { frame.setDecisionsInBox(shouldRemove = true, 30f, 30f, 70f, 70f) }
        assertCountsMatch(frame)
        daemon.holdLists!!.countDown()
        await("the reload's counts") { frame.info.value!!.numPositiveOutliers == 1 }
        assertCountsMatch(frame)
    }
}
