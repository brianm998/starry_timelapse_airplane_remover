package com.star.desktop.ui.windows

import com.star.desktop.i18n.Strings
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals

/** E6 of the parity plan: the outlier window's title names the frame it lists, as the gui's does ("Outliers for frame N"). */
class OutlierWindowTitleTest {
    @BeforeTest fun setUp() { Strings.setOverride("en") }
    @AfterTest fun tearDown() { Strings.setOverride(null) }

    @Test fun theTitleNamesTheFrameBeingLookedAt() {
        assertEquals("Outliers for frame 0", outlierWindowTitle(null, 0))
        assertEquals("Outliers for frame 1", outlierWindowTitle(null, 1))
    }

    @Test fun anInformationClicksFrameWinsOverTheOneBeingLookedAt() {
        assertEquals("Outliers for frame 4", outlierWindowTitle(4, 1))
    }
}
