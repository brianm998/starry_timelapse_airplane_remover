package com.star.desktop.ui.loading

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.domain.LoadingProgress
import com.star.desktop.i18n.localized
import com.star.desktop.ui.components.ScaledArtImage
import com.star.desktop.ui.components.StarArt
import com.star.desktop.ui.theme.StarColors
import com.star.desktop.ui.components.StarSpinner

private val LOADING_RING_SIZE = 260.dp
private val LOADING_RING_STROKE = 14.dp

/** The import robot's height inside a progress ring: 60% of the ring's inner diameter, at most 120 dp (0 when there is no inner room). */
internal fun loadingRingArtSize(outerDiameter: Dp, stroke: Dp): Dp {
    val inner = outerDiameter - stroke * 2
    return if (inner.value <= 0f) 0.dp else minOf(inner * 0.6f, 120.dp)
}

/**
 * The screen shown while a source opens (macOS `ImageSequenceLoadingView`): what is being opened, a ring that fills as the video's frames are
 * extracted and then as the frames are loaded (a spinner while the video is only being examined), what it has done so far, and a Cancel that
 * really stops the open: the daemon gives up, stops ffmpeg if it was decoding, and leaves no session behind.
 */
@Composable
fun OpeningView(progress: LoadingProgress, onCancel: () -> Unit, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(24.dp),
            modifier = Modifier.padding(32.dp),
        ) {
            Text(progress.title, color = StarColors.textPrimary, fontSize = 22.sp, maxLines = 2, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center)
            val fraction = progress.fraction
            if (fraction != null) {
                // The robot and the caption are one column centred in the ring, the robot on top and the caption below, with a gap so they never touch.
                // When a stage is done the next has not reported yet: say so in green, with the spinner that says more is coming.
                Box(Modifier.size(LOADING_RING_SIZE), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(
                        progress = { fraction }, modifier = Modifier.size(LOADING_RING_SIZE), color = StarColors.accent, trackColor = StarColors.cellDefault,
                        strokeWidth = LOADING_RING_STROKE,
                    )
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(20.dp, Alignment.CenterVertically),
                        modifier = Modifier.size(LOADING_RING_SIZE - LOADING_RING_STROKE * 2),
                    ) {
                        ScaledArtImage(StarArt.ART_IMPORT, loadingRingArtSize(LOADING_RING_SIZE, LOADING_RING_STROKE))
                        Text(progress.caption, color = if (progress.isComplete) StarColors.green else StarColors.textPrimary, fontSize = 15.sp, textAlign = TextAlign.Center)
                        if (progress.isComplete) StarSpinner(modifier = Modifier.size(24.dp), color = StarColors.textSecondary, strokeWidth = 2.dp)
                    }
                }
            } else {
                StarSpinner(modifier = Modifier.size(64.dp), color = StarColors.accent)
                Text(progress.caption, color = if (progress.isComplete) StarColors.green else StarColors.textPrimary, fontSize = 15.sp)
                if (progress.isComplete) StarSpinner(modifier = Modifier.size(24.dp), color = StarColors.textSecondary, strokeWidth = 2.dp)
            }
            OutlinedButton(onClick = onCancel, modifier = Modifier.testTag("loading.cancel")) { Text(localized("ui.cancel"), fontSize = 16.sp) }
        }
    }
}
