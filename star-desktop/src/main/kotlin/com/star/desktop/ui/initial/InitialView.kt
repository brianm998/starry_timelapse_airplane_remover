package com.star.desktop.ui.initial

import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.util.lerp
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.draganddrop.dragAndDropTarget
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draganddrop.DragAndDropEvent
import androidx.compose.ui.draganddrop.DragAndDropTarget
import androidx.compose.ui.draganddrop.awtTransferable
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.Dp
import com.star.desktop.ui.components.ArtImage
import com.star.desktop.ui.components.StarArt
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.ui.components.HoverTip
import com.star.desktop.ui.app.AppViewModel
import com.star.desktop.ui.components.resourcePainter
import com.star.desktop.ui.theme.StarColors
import java.io.File
import com.star.desktop.ui.theme.StarType
import com.star.desktop.util.headingVersion
import com.star.desktop.i18n.localized

/** The startup screen (macOS `StartupView`/`InitialView`): open actions, a drop zone, recent files. */
@OptIn(ExperimentalFoundationApi::class, ExperimentalComposeUiApi::class)
@Composable
fun InitialView(vm: AppViewModel, modifier: Modifier = Modifier) {
    val recent by vm.recentFiles.collectAsState()

    val expansion = remember { DropExpansion() }
    val dropTarget = remember(vm) { windowDropTarget(expansion) { files -> handleDroppedFiles(vm, files) } }
    var zoneRect by remember { mutableStateOf(Rect.Zero) }
    val grow by animateFloatAsState(if (expansion.expanded) 1f else 0f, animationSpec = tween(250), label = "dropZoneGrow")
    val density = LocalDensity.current
    BoxWithConstraints(
        modifier.fillMaxSize().background(StarColors.appBackground)
            // The whole window takes the drop, so one anywhere lands; only file drags count, as the gui's does.
            .dragAndDropTarget(shouldStartDragAndDrop = { runCatching { isFileDrag(it.awtTransferable) }.getOrDefault(false) }, target = dropTarget)
            .drawWithContent {
                drawContent()
                // The dashed rectangle grows from the zone's rect to the window (inset by the zone's 16dp padding) while a drag is in the window.
                if (grow > 0f) {
                    val inset = with(density) { 16.dp.toPx() }
                    val full = Rect(inset, inset, size.width - inset, size.height - inset)
                    drawDropRect(lerpRect(zoneRect, full, grow), grow)
                }
            },
    ) {
        // The night-sky still, cropped (never stretched); the intro video covers it when it plays, and draws nothing when it is missing.
        Image(
            painter = resourcePainter(StarArt.ART_WELCOME_BACKGROUND.resourcePath),
            contentDescription = null,
            contentScale = ContentScale.Crop,
            modifier = Modifier.fillMaxSize(),
        )
        IntroVideoBackground()
        // A background layer: above the sky and video, below all the content, taking no room from it.
        ArtImage(StarArt.ART_GREETER, Modifier.align(WelcomeArt.greeterAlignment).padding(WelcomeArt.greeterMargin))
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            // The whole window, as the gui's VStack is: the header, then a drop zone that takes the room there is, then the Load buttons.
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(20.dp),
                modifier = Modifier.fillMaxSize().padding(40.dp),
            ) {
                // The gui's heading: its own version at once (this build's until the engine says its own), subtitle and buttons at largeTitle.
                val engineStatus by vm.engineStatus.collectAsState()
                ArtImage(StarArt.ART_WORDMARK)
                Text(localized("ui.welcome_to_star", headingVersion(engineStatus)), color = Color.White, style = StarType.largeTitle)
                Text(localized("ui.the_starry_timelapse_airplane_remover"), color = Color.White, style = StarType.largeTitle)
                HoverTip(localized("ui.tell_me_how_to_us_this_software")) {
                    OutlinedButton(onClick = vm::openInfoDialog) { TiledLabel(StarArt.ART_TILE_LEARN, localized("ui.learn_about_star")) }
                }

                // The gui's Spacer / FinderStyleDropZone / Spacer, its zone capped at 1200x800 and at least 280x150 inside 16dp of padding.
                Box(Modifier.weight(1f).fillMaxWidth().padding(16.dp), contentAlignment = Alignment.Center) {
                    Box(Modifier.widthIn(min = 280.dp, max = 1200.dp).heightIn(min = 150.dp, max = 800.dp).fillMaxSize()) {
                        HoverTip(localized("ui.load_an_image_sequence_yet_to_be_processed")) {
                            DropZone(
                                isHovering = expansion.expanded,
                                onBounds = { zoneRect = it },
                                onOpenSequence = { open(vm, OpenKind.SEQUENCE) },
                            )
                        }
                    }
                }

                // The gui's labels, order and hover texts (S8): Load Video, Load Image Sequence, Load Config.
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    HoverTip(localized("ui.load_a_video_to_process_make_sure_lots_of")) {
                        OutlinedButton(onClick = { open(vm, OpenKind.VIDEO) }) { TiledLabel(tileArt(OpenKind.VIDEO), localized("ui.load_video")) }
                    }
                    HoverTip(localized("ui.load_video_from_url_help")) {
                        OutlinedButton(onClick = vm::openDownloadVideo, modifier = Modifier.testTag("startup.load_video_from_url")) {
                            TiledLabel(tileArt(OpenKind.VIDEO), localized("ui.load_video_from_url"))
                        }
                    }
                    HoverTip(localized("ui.load_an_image_sequence_yet_to_be_processed")) {
                        OutlinedButton(onClick = { open(vm, OpenKind.SEQUENCE) }) { TiledLabel(tileArt(OpenKind.SEQUENCE), localized("ui.load_image_sequence")) }
                    }
                    HoverTip(localized("ui.load_a_json_config_file_from_a_previous_run")) {
                        OutlinedButton(onClick = { open(vm, OpenKind.CONFIG) }) { TiledLabel(tileArt(OpenKind.CONFIG), localized("ui.load_config")) }
                    }
                }

                if (recent.isNotEmpty()) {
                    Spacer(Modifier.height(4.dp))
                    HoverTip(localized("ui.open_a_recently_processed_sequence")) {
                        Text(localized("ui.open_recent"), color = StarColors.textSecondary, fontSize = 12.sp, modifier = Modifier.fillMaxWidth())
                    }
                    RecentFilesList(
                        recent = recent,
                        onOpen = { path -> openPath(vm, path) },
                        onRemove = vm::removeRecent,
                    )
                }
            }
        }
    }
}

/** The picture in the drop zone: the catching robot while a file is dragged over it, the drop target otherwise. */
internal fun dropZoneArt(hovering: Boolean): StarArt = if (hovering) StarArt.ART_DROP_HOVER else StarArt.ART_DROP

/**
 * Whether a file drag is in the start window, which makes the drop zone grow to cover it (the gui's `InitialView` `dropExpanded`).
 * Entering sets it, leaving, ending or dropping clears it.
 */
internal class DropExpansion {
    var expanded by mutableStateOf(false)
        private set
    fun entered() { expanded = true }
    fun exited() { expanded = false }
    fun dropped() { expanded = false }
}

/** The window-wide drop target: every drop anywhere opens through [onFiles], exactly as the zone's own target did. */
@OptIn(ExperimentalFoundationApi::class, ExperimentalComposeUiApi::class)
internal fun windowDropTarget(expansion: DropExpansion, onFiles: (List<File>) -> Unit): DragAndDropTarget =
    object : DragAndDropTarget {
        override fun onEntered(event: DragAndDropEvent) { expansion.entered() }
        override fun onExited(event: DragAndDropEvent) { expansion.exited() }
        override fun onEnded(event: DragAndDropEvent) { expansion.exited() }
        override fun onDrop(event: DragAndDropEvent): Boolean {
            expansion.dropped()
            val files = droppedFiles(event.awtTransferable)
            if (files.isEmpty()) return false
            onFiles(files)
            return true
        }
    }

internal fun lerpRect(a: Rect, b: Rect, t: Float): Rect =
    Rect(lerp(a.left, b.left, t), lerp(a.top, b.top, t), lerp(a.right, b.right, t), lerp(a.bottom, b.bottom, t))

/** The accent dashed 8pt-cornered border and 0.15 fill of a targeted zone, drawn over [rect] (fading in with [alpha]). */
private fun DrawScope.drawDropRect(rect: Rect, alpha: Float) {
    val stroke = 2.dp.toPx()
    drawRoundRect(
        color = StarColors.accent.copy(alpha = 0.15f * alpha),
        topLeft = rect.topLeft, size = rect.size, cornerRadius = CornerRadius(8.dp.toPx()),
    )
    drawRoundRect(
        color = StarColors.accent,
        topLeft = Offset(rect.left + stroke / 2, rect.top + stroke / 2),
        size = Size(rect.width - stroke, rect.height - stroke),
        cornerRadius = CornerRadius(8.dp.toPx()),
        style = Stroke(stroke, pathEffect = PathEffect.dashPathEffect(floatArrayOf(5.dp.toPx(), 5.dp.toPx()))),
    )
}

@Composable
private fun DropZone(isHovering: Boolean, onBounds: (Rect) -> Unit, onOpenSequence: () -> Unit) {
    // While a drag is in the window the growing rectangle drawn by InitialView is the border, so the zone draws none of its own.
    val borderColor = if (isHovering) StarColors.accent else Color.White
    val shape = RoundedCornerShape(8.dp)
    // The gui's FinderStyleDropZone: a 2pt dashed 8pt-cornered border, white until a drag is over it, then accent with a 0.15 fill.
    Box(
        Modifier
            .fillMaxSize()
            .testTag("startup.dropzone")
            .onGloballyPositioned { onBounds(it.boundsInRoot()) }
            .clip(shape)
            .drawBehind {
                if (isHovering) return@drawBehind
                val stroke = 2.dp.toPx()
                drawRoundRect(
                    color = borderColor,
                    topLeft = Offset(stroke / 2, stroke / 2),
                    size = Size(size.width - stroke, size.height - stroke),
                    cornerRadius = CornerRadius(8.dp.toPx()),
                    style = Stroke(stroke, pathEffect = PathEffect.dashPathEffect(floatArrayOf(5.dp.toPx(), 5.dp.toPx()))),
                )
            }
            .clickable(onClick = onOpenSequence),
        contentAlignment = Alignment.Center,
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            // Both pictures sit in the same 96 dp box, so the zone keeps its size when one replaces the other.
            Crossfade(targetState = dropZoneArt(isHovering), animationSpec = tween(150), label = "dropZoneArt") { art ->
                Box(Modifier.size(96.dp), contentAlignment = Alignment.Center) { ArtImage(art) }
            }
            Text(localized("ui.drop_a_video_an_image_sequence_or_an"), color = Color.White, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}

/** Open the dropped files, routing them via [resolveDrop] (mirrors macOS `InitialView.handleDrop`). */
private fun handleDroppedFiles(vm: AppViewModel, files: List<File>) {
    when (val outcome = resolveDrop(files) ?: return) {
        is MissingFile -> vm.report(localized("ui.file_does_not_exist", outcome.path))
        is OpenAction -> when (outcome.kind) {
            OpenKind.SEQUENCE -> vm.requestSequence(outcome.path)
            OpenKind.VIDEO -> vm.openVideo(outcome.path)
            OpenKind.CONFIG -> vm.openConfig(outcome.path)
        }
    }
}

@Composable
private fun RecentFilesList(recent: List<String>, onOpen: (String) -> Unit, onRemove: (String) -> Unit) {
    LazyColumn(
        modifier = Modifier.fillMaxWidth().heightInCapped(),
        contentPadding = PaddingValues(vertical = 2.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        items(recent, key = { it }) { path ->
            val file = File(path)
            // A session's config.json is named config.json whichever sequence it belongs to, so a row for one
            // is titled by the folder it sits in, which names the sequence.
            val isConfig = file.extension.equals("json", ignoreCase = true)
            val title = if (isConfig) file.parentFile?.name ?: file.name else file.name
            val location = if (isConfig) file.parentFile?.parent else file.parent
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(4.dp))
                    .background(StarColors.sidePanel.copy(alpha = 0.4f))
                    .clickable { onOpen(path) }
                    .testTag("startup.recent.open")
                    .padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text(title, color = StarColors.textPrimary, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(location ?: path, color = StarColors.textDisabled, fontSize = 10.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                Spacer(Modifier.width(8.dp))
                HoverTip(localized("ui.remove_from_recent")) {
                    Box(
                        Modifier.size(20.dp).clip(RoundedCornerShape(10.dp)).clickable { onRemove(path) }.testTag("startup.recent.remove"),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text("✕", color = StarColors.textDisabled, fontSize = 12.sp)
                    }
                }
            }
        }
    }
}

private fun open(vm: AppViewModel, kind: OpenKind) {
    val path = when (kind) {
        OpenKind.SEQUENCE -> chooseDirectory()
        OpenKind.VIDEO -> chooseFile(localized("ui.open_video_title"))
        OpenKind.CONFIG -> chooseFile(localized("ui.resume_from_config_title"), setOf("json"))
    } ?: return
    when (kind) {
        OpenKind.SEQUENCE -> vm.requestSequence(path)
        OpenKind.VIDEO -> vm.openVideo(path)
        OpenKind.CONFIG -> vm.openConfig(path)
    }
}

private fun openPath(vm: AppViewModel, path: String) {
    when (inferOpenKind(path)) {
        OpenKind.SEQUENCE -> vm.requestSequence(path)
        OpenKind.VIDEO -> vm.openVideo(path)
        OpenKind.CONFIG -> vm.openConfig(path)
    }
}

private fun Modifier.heightInCapped(): Modifier = this.then(Modifier.height(220.dp))

/** The tile and the word of a Welcome button, side by side. */
@Composable
private fun TiledLabel(tile: StarArt, text: String) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        ArtImage(tile)
        Text(text, style = StarType.largeTitle)
    }
}

/** The 48 dp tile beside the button that opens this kind (Learn about Star uses ART_TILE_LEARN). */
fun tileArt(kind: OpenKind): StarArt = when (kind) {
    OpenKind.VIDEO -> StarArt.ART_TILE_LOAD_VIDEO
    OpenKind.SEQUENCE -> StarArt.ART_TILE_LOAD_SEQUENCE
    OpenKind.CONFIG -> StarArt.ART_TILE_LOAD_CONFIG
}

/** Where the Welcome screen's pictures go; the gui's `WelcomeArt` enum has the same numbers. */
object WelcomeArt {
    val greeterMargin: Dp = 16.dp
    /** The corner the greeter stands in; behind the content (which may cover it in a small window). */
    val greeterAlignment: Alignment = Alignment.TopStart
    /** The part of art_robot_and_dog the Information dialog's banner shows, as fractions of its height. */
    const val BANNER_TOP = 0.30
    const val BANNER_BOTTOM = 0.95
    val bannerWidth: Dp = 680.dp
    val bannerHeight: Dp = Math.round(StarArt.ART_ROBOT_AND_DOG.height * (BANNER_BOTTOM - BANNER_TOP)).toInt().dp
}
