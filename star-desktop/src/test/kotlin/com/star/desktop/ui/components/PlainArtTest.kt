package com.star.desktop.ui.components

import androidx.compose.ui.Modifier
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.runDesktopComposeUiTest
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals

/** Plain art (ticket #1607) keeps the layout of the art and drops the bitmap; unset, nothing changes. */
@OptIn(ExperimentalTestApi::class)
class PlainArtTest {
    @AfterTest fun clear() { System.clearProperty(PLAIN_ART_PROPERTY); System.clearProperty(PLAIN_PICTURES_PROPERTY) }

    private fun sizes(): Pair<Pair<Int, Int>, Pair<Int, Int>> {
        var scaled = 0 to 0
        var fixed = 0 to 0
        runDesktopComposeUiTest {
            setContent {
                ScaledArtImage(StarArt.ART_IMPORT, 96.dp, Modifier.testTag("scaled"))
                ArtImage(StarArt.ART_IMPORT, Modifier.testTag("fixed"), fitting = 64)
            }
            val s = onNodeWithTag("scaled").fetchSemanticsNode().size
            val f = onNodeWithTag("fixed").fetchSemanticsNode().size
            scaled = s.width to s.height
            fixed = f.width to f.height
        }
        return scaled to fixed
    }

    @Test
    fun plainArtKeepsLayout() {
        val real = sizes()
        System.setProperty(PLAIN_ART_PROPERTY, "true")
        assertEquals(real, sizes())
    }

    @Test
    fun unsetByDefault() = assertEquals(false, plainArt())

    @Test
    fun picturesUnsetByDefault() = assertEquals(false, plainPictures())

    @Test
    fun picturesEnabledOnlyByProperty() {
        System.setProperty(PLAIN_PICTURES_PROPERTY, "true")
        assertEquals(true, plainPictures())
        assertEquals(false, plainArt())
    }
}
