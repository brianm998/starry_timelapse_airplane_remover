package com.star.desktop.ui.windows

import com.star.desktop.ui.sequence.edit.OutlierOverlay
import com.star.proto.OutlierGroup
import kotlin.test.Test
import kotlin.test.assertEquals

/** The per-frame refill of the outlier window (decision 2478): with nothing named it lists the large groups of whichever frame it is given. */
class OutlierWindowRowsTest {
    private fun group(id: Int, size: Long) = OutlierGroup.newBuilder().setId(id).setSize(size).build()
    private val big = OutlierOverlay.SMALL_GROUP_PIXELS + 1L

    @Test fun nothingNamedListsTheLargeGroupsOfTheFrame() {
        val frame0 = listOf(group(1, big), group(2, 3), group(3, big))
        assertEquals(listOf(1, 3), outlierWindowGroupIds(null, frame0))
    }

    @Test fun aNewFrameRelistsItsOwnGroups() {
        val frame0 = listOf(group(1, big), group(2, big))
        val frame1 = listOf(group(7, big))
        assertEquals(listOf(1, 2), outlierWindowGroupIds(null, frame0))
        assertEquals(listOf(7), outlierWindowGroupIds(null, frame1))
    }

    @Test fun namedGroupsWinOverTheFrame() {
        assertEquals(listOf(5), outlierWindowGroupIds(listOf(5), listOf(group(1, big))))
    }
}
