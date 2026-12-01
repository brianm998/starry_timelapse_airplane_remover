package com.star.desktop.ui.dialogs

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.runComposeUiTest
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.star.desktop.i18n.Strings
import com.star.desktop.i18n.localized
import com.star.desktop.ui.theme.StarTheme
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** The processing modal's thumbnail swaps only once the new picture is loaded, and keeps its place whatever the status beside it says. */
@OptIn(ExperimentalTestApi::class, ExperimentalCoroutinesApi::class)
class ProcessingThumbnailTest {
    @AfterTest fun systemLanguage() = Strings.setOverride(null)

    /** Loads that finish when the test says so. */
    private class Loads {
        val asked = ArrayList<Int>()
        private val waiting = HashMap<Int, CompletableDeferred<String?>>()
        suspend fun load(index: Int): String? {
            asked += index
            return CompletableDeferred<String?>().also { waiting[index] = it }.await()
        }
        fun finish(index: Int, picture: String?) = waiting.remove(index)!!.complete(picture)
    }

    /** A2 */
    @Test fun theOldPictureStaysUntilTheNewOneIsLoaded() = runTest {
        val loads = Loads()
        val swap = ThumbnailSwap(minSwapMillis = 0, retryMillis = 0, load = loads::load)
        val wanted = MutableStateFlow<Int?>(null)
        val job = launch { swap.follow(wanted) }
        runCurrent()
        assertNull(swap.shown)

        wanted.value = 1; runCurrent()
        loads.finish(1, "one"); runCurrent()
        assertEquals("one", swap.shown)

        wanted.value = 2; runCurrent()
        assertEquals("one", swap.shown, "still loading the new picture")
        // Newer frames arriving during a load do not cut it short; the newest is loaded next.
        wanted.value = 3; runCurrent()
        wanted.value = 4; runCurrent()
        loads.finish(2, "two"); runCurrent()
        assertEquals("two", swap.shown)
        loads.finish(4, "four"); runCurrent()
        assertEquals("four", swap.shown)
        assertEquals(listOf(1, 2, 4), loads.asked)

        // No complete frame for a moment, then one that will not load: the picture stays.
        wanted.value = null; runCurrent()
        assertEquals("four", swap.shown)
        wanted.value = 5; runCurrent()
        repeat(ThumbnailSwap.ATTEMPTS) { loads.finish(5, null); runCurrent() }
        assertEquals("four", swap.shown)
        job.cancel()
    }

    /** A1 */
    @Test fun theThumbnailDoesNotMoveWithTheLimitedByText() {
        for (language in listOf("en", "de")) {
            Strings.setOverride(language)
            runComposeUiTest {
                var status by mutableStateOf<String?>(null)
                setContent {
                    StarTheme {
                        Box(Modifier.size(600.dp, 600.dp), contentAlignment = Alignment.Center) {
                            ProcessingHeader(
                                frameStatus = "", overall = null, headline = null,
                                thumbnail = { ProcessingThumbnailBox(null) },
                                resources = { ResourceProfileContent("full", status, stacked = false, statusWidth = rememberResourceStatusWidth()) {} },
                            )
                        }
                    }
                }
                waitForIdle()
                val first = onNodeWithTag("processing.thumbnail").getUnclippedBoundsInRoot()
                for (next in resourceStatusCandidates() + localized("ui.use_status_limited", "disk /Volumes/sp") + localized("ui.use_status_limited", "disk /Volumes/A rather long name for an external backup volume")) {
                    status = next
                    waitForIdle()
                    val bounds = onNodeWithTag("processing.thumbnail").getUnclippedBoundsInRoot()
                    assertEquals(first.left, bounds.left, "$language: $next")
                    assertEquals(first.top, bounds.top, "$language: $next")
                }
            }
        }
    }
}
