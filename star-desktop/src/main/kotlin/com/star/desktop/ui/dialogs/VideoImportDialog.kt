package com.star.desktop.ui.dialogs

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Checkbox
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.ui.components.ArtImage
import com.star.desktop.ui.components.modalScrim
import com.star.desktop.ui.components.defaultAction
import com.star.desktop.domain.FrameFormatChoice
import com.star.desktop.domain.TiffCompressionChoice
import com.star.desktop.domain.VideoImport
import com.star.desktop.domain.VideoImportOptions
import com.star.desktop.ui.components.ScaledArtImage
import com.star.desktop.ui.components.StarArt
import com.star.desktop.i18n.localized
import com.star.desktop.ui.theme.StarColors
import com.star.desktop.ui.theme.StarShapes
import com.star.proto.ProbeVideoResponse
import java.io.File

/**
 * Asks how the frames of a video are to be written before any of it is decoded (macOS `VideoImportSheetView`): 16 bit or 8 bit tiff, or jpeg
 * with a quality, defaulting to 16 bit tiff and jpeg at 80. Says how much disk that takes once the daemon has read the video's header, if
 * it could tell how long the video is; [probe] is that read, run once.
 */
@Composable
fun VideoImportDialog(
    videoPath: String,
    probe: suspend (String) -> ProbeVideoResponse?,
    onImport: (VideoImportOptions) -> Unit,
    onCancel: () -> Unit,
    freeSpace: suspend (String) -> Long? = { null },
    freeSpacePollMs: Long = LocalFreeSpacePollMs.current,
) {
    var format by remember { mutableStateOf(FrameFormatChoice.TIFF16) }
    var quality by remember { mutableFloatStateOf(VideoImport.DEFAULT_JPEG_QUALITY.toFloat()) }
    var compression by remember { mutableStateOf(TiffCompressionChoice.PACKBITS) }
    val info by produceState<ProbeVideoResponse?>(null, videoPath) { value = runCatching { probe(videoPath) }.getOrNull() }
    // On by default where any frame can be had cheaply; once the user has touched the box, what the probe finds no longer changes it.
    var outputDir by remember { mutableStateOf<String?>(null) }
    var background by remember { mutableStateOf(false) }
    var backgroundChosen by remember { mutableStateOf(false) }
    LaunchedEffect(info) { println("DIAG ${System.nanoTime() / 1000} probe info=${info != null} chosen=$backgroundChosen"); if (!backgroundChosen) background = VideoImport.extractInBackgroundByDefault(info) }

    // Return starts the import and Esc cancels; a click outside the card does neither.
    val importNow = { println("DIAG ${System.nanoTime() / 1000} importNow background=$background info=${info != null}"); onImport(VideoImportOptions(format, quality.toInt(), compression, background, outputDir)) }
    Box(Modifier.fillMaxSize().background(StarColors.scrim).modalScrim().defaultAction(importNow, onEscape = onCancel), contentAlignment = Alignment.Center) {
        Column(
            modifier = Modifier
                .widthIn(max = 520.dp)
                .clip(StarShapes.card)
                .background(StarColors.prefsCard)
                .clickable(enabled = false) {}
                .verticalScroll(rememberScrollState())
                .padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                ScaledArtImage(StarArt.ART_IMPORT, 96.dp)
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(localized("ui.video_import_title"), color = StarColors.textPrimary, fontWeight = FontWeight.SemiBold, fontSize = 18.sp)
                    Text(File(videoPath).name, color = StarColors.textPrimary, fontSize = 13.sp)
                    Text(localized("ui.video_import_blurb"), color = StarColors.textSecondary, fontSize = 12.sp)
                }
            }

            Text(localized("ui.video_frame_format"), color = StarColors.textSecondary, fontSize = 12.sp)
            FrameFormatChoice.entries.forEach { choice ->
                Row(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(4.dp)).testTag("videoimport.format.${choice.name.lowercase()}").clickable { format = choice },
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    RadioButton(selected = format == choice, onClick = { format = choice })
                    ArtImage(formatArt(choice), Modifier.padding(end = 8.dp))
                    Text(localized(choice.labelKey), color = StarColors.textPrimary, fontSize = 13.sp)
                }
            }

            val q = quality.toInt()
            if (format == FrameFormatChoice.JPEG) {
                Text(localized("ui.jpeg_quality", q), color = StarColors.textPrimary, fontSize = 12.sp)
                Slider(
                    value = quality,
                    onValueChange = { quality = it },
                    valueRange = VideoImport.MIN_JPEG_QUALITY.toFloat()..VideoImport.MAX_JPEG_QUALITY.toFloat(),
                    steps = VideoImport.MAX_JPEG_QUALITY - VideoImport.MIN_JPEG_QUALITY - 1,
                    modifier = Modifier.fillMaxWidth(),
                )
            }

            // Both tiffs say how they are compressed; jpeg has no such choice.
            if (format != FrameFormatChoice.JPEG) {
                Text(localized("ui.tiff_compression"), color = StarColors.textSecondary, fontSize = 12.sp)
                TiffCompressionChoice.entries.forEach { choice ->
                    Row(
                        Modifier.fillMaxWidth().clip(RoundedCornerShape(4.dp))
                            .testTag("videoimport.compression.${choice.name.lowercase()}").clickable { compression = choice },
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RadioButton(selected = compression == choice, onClick = { compression = choice })
                        Text(localized(choice.labelKey), color = StarColors.textPrimary, fontSize = 13.sp)
                    }
                }
                Text(localized("ui.tiff_compression_help"), color = StarColors.textSecondary, fontSize = 11.sp)
            }

            // Nothing until the header has been read; then the estimate, or why there is none.
            info?.let { p ->
                val bytes = VideoImport.estimatedBytes(p, format, q, compression)
                if (bytes != null) {
                    Text(
                        localized("ui.video_import_disk_usage", VideoImport.formatBytes(bytes), p.frameCount, p.width, p.height),
                        color = StarColors.textPrimary, fontSize = 12.sp,
                    )
                } else {
                    Text(localized("ui.video_import_disk_unknown"), color = StarColors.textSecondary, fontSize = 12.sp)
                }
            }

            // Where the frames, the output and the working files go, and whether the volume has room for them.
            val frameBytes = info?.let { VideoImport.estimatedBytes(it, format, q, compression) }
            WorkingLocationSection(videoPath, outputDir, { outputDir = it }, inputBytes = frameBytes, frameBytes = frameBytes, frameCount = info?.frameCount ?: 0, width = info?.width ?: 0, height = info?.height ?: 0, freeSpace = freeSpace, pollMs = freeSpacePollMs)

            // Start working while the frames are still being extracted. The help says why this is off for H.264 and the like.
            Row(
                Modifier.fillMaxWidth().clip(RoundedCornerShape(4.dp)).testTag("videoimport.background")
                    .clickable { println("DIAG ${System.nanoTime() / 1000} row toggled from $background"); background = !background; backgroundChosen = true },
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Checkbox(checked = background, onCheckedChange = { println("DIAG ${System.nanoTime() / 1000} checkbox set $it"); background = it; backgroundChosen = true })
                Text(localized("ui.video_import_background"), color = StarColors.textPrimary, fontSize = 13.sp)
            }
            Text(localized("ui.video_import_background_help"), color = StarColors.textSecondary, fontSize = 11.sp)

            Row(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.End)) {
                OutlinedButton(onClick = onCancel) { Text(localized("ui.cancel")) }
                Button(
                    onClick = importNow,
                    colors = ButtonDefaults.buttonColors(containerColor = StarColors.accent),
                    modifier = Modifier.testTag("videoimport.import"),
                ) { Text(localized("ui.video_import_start")) }
            }
        }
    }
}

/** The tile shown beside a frame format's label (macOS `FrameDecodeFormat.Kind.art`). */
internal fun formatArt(choice: FrameFormatChoice): StarArt = when (choice) {
    FrameFormatChoice.TIFF16 -> StarArt.ART_FORMAT_TIFF16
    FrameFormatChoice.TIFF8 -> StarArt.ART_FORMAT_TIFF8
    FrameFormatChoice.JPEG -> StarArt.ART_FORMAT_JPEG
}
