package com.star.desktop.ui.sequence

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import com.star.desktop.ui.components.widestWord
import com.star.desktop.ui.theme.StarShapes
import com.star.desktop.ui.theme.StarType
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.semantics.text
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.foundation.clickable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import com.star.desktop.domain.FrameNumberInput
import com.star.desktop.ui.components.GlyphButton
import com.star.desktop.ui.components.HoverTip
import com.star.desktop.ui.theme.StarColors
import com.star.desktop.i18n.localized

/** The bar under the frame: the pickers, playback buttons, status, editable frame number and filmstrip toggle, always in one row. */
@Composable
fun BottomControls(app: com.star.desktop.ui.app.AppViewModel, vm: SequenceViewModel, modifier: Modifier = Modifier) {
    val idx by vm.currentIndex.collectAsState()
    val playing by vm.isPlaying.collectAsState()
    val showFilmstrip by vm.showFilmstrip.collectAsState()
    val mode by vm.mode.collectAsState()
    val content = bottomBarContent(vm)
    val widths = BottomBarLevel.entries.associateWith { bottomBarWidth(content, it) }
    val scroll = rememberScrollState()

    BoxWithConstraints(modifier.fillMaxWidth().padding(horizontal = 12.dp).height(BOTTOM_BAR_HEIGHT).testTag("bottom.bar")) {
        val level = BottomBarLevel.level(maxWidth) { widths.getValue(it) }
        CompositionLocalProvider(LocalBottomBarLevel provides level) {
            BottomBarRow(
                Modifier.horizontalScroll(scroll).widthIn(min = maxWidth),
                left = {
                    // "[edit] with [original] frames" at the left, as the gui has it; not there while the sequence plays.
                    Box(Modifier.testTag("bottom.left")) { if (!playing) ModeAndViewPickers(vm, mode) }
                },
                transport = {
                    TransportButtons(vm)
                },
                right = {
                    Row(Modifier.testTag("bottom.right"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        // Process / Show Progress and Render Video, which used to sit at the top of the left panel; the left panel is the edit view's.
                        if (mode == com.star.desktop.domain.InteractionMode.EDIT) ProcessingButtons(app, vm)

                        // What a run is doing, with its Stop, in every mode; scrub and grid hide it while playing (macOS: nothing else competes then).
                        if (mode == com.star.desktop.domain.InteractionMode.EDIT || !playing) ProcessingStatus(vm, mode)
                        // The rest of the read-outs are the edit view's: what the frame is doing, its outlier counts, and what is being saved.
                        if (mode == com.star.desktop.domain.InteractionMode.EDIT) BottomStatus(vm)

                        // The frame number is not shown while playing (macOS), when it would only blur past.
                        if (!playing) EditableFrameNumber(idx, vm.frameCount, onSet = vm::setCurrentIndex)

                        // filmstrip toggle (the playback speed is the Display section's picker, as in the gui)
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            GlyphButton(if (showFilmstrip) "▥" else "▤", localized("ui.toggle_filmstrip"), vm::toggleFilmstrip, size = 26, fontSize = 14)
                            if (mode == com.star.desktop.domain.InteractionMode.EDIT) {
                                com.star.desktop.ui.components.HoverTip(localized("ui.show_settings")) {
                                    GlyphButton("⚙", localized("ui.show_settings"), app::openSettings, size = 26, fontSize = 16)
                                }
                            }
                        }
                    }
                },
            )
        }
    }
}

/**
 * The playback buttons: up to 8 when stopped; collapses to just play/pause while playing (macOS). A tight bar leaves out first / last, then
 * the fast-skip pair; their keys are KeyHandling's, so they still answer.
 */
@Composable
internal fun TransportButtons(vm: SequenceViewModel) {
    val idx by vm.currentIndex.collectAsState()
    val playing by vm.isPlaying.collectAsState()
    val skip by vm.fastSkipAmount.collectAsState()
    val selected by vm.selected.collectAsState()
    val level = LocalBottomBarLevel.current
    Row(Modifier.testTag("bottom.transport"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        if (playing) {
            GlyphButton("⏸", localized("ui.transport_pause"), vm::togglePlayback, size = 40, fontSize = 24, tint = StarColors.blue)
        } else {
            // With several frames selected the arrows go round them, so there is no start or end to be at.
            val atStart = idx <= 0 && selected.size <= 1
            val atEnd = idx >= vm.frameCount - 1 && selected.size <= 1
            val multi = vm.frameCount > 1
            val ends = level < BottomBarLevel.NO_ENDS
            val skips = level < BottomBarLevel.NO_SKIPS
            if (ends) GlyphButton("⏮", localized("ui.transport_first_frame"), vm::goToFirst, enabled = !atStart)
            if (skips) GlyphButton("⏪", localized("ui.transport_back_frames", skip), vm::fastPrevious, enabled = !atStart)
            GlyphButton("◂", localized("ui.transport_previous_frame"), vm::previous, enabled = !atStart, fontSize = 13)
            GlyphButton("◀", localized("ui.transport_play_reverse"), vm::playReverse, enabled = multi, size = 40, fontSize = 20)
            GlyphButton("▶", localized("ui.transport_play"), vm::playForward, enabled = multi, size = 40, fontSize = 20)
            GlyphButton("▸", localized("ui.transport_next_frame"), vm::next, enabled = !atEnd, fontSize = 13)
            if (skips) GlyphButton("⏩", localized("ui.transport_forward_frames", skip), vm::fastForward, enabled = !atEnd)
            if (ends) GlyphButton("⏭", localized("ui.transport_last_frame"), vm::goToLast, enabled = !atEnd)
        }
    }
}

/** What the bar's width depends on, read from the session. */
@Composable
internal fun bottomBarContent(vm: SequenceViewModel): BottomBarContent {
    val mode by vm.mode.collectAsState()
    val processing by vm.isProcessing.collectAsState()
    val rendering by vm.rendering.collectAsState()
    val states by vm.frameStates.collectAsState()
    val refinementPending by vm.refinementPending.collectAsState()
    val viewMode by vm.viewMode.collectAsState()
    val total = vm.frameCount
    val complete = remember(states, total) { com.star.desktop.domain.FrameStateCounts(states, total).complete }
    return BottomBarContent(
        mode, processing,
        com.star.desktop.domain.ProcessingButtonsLayout.current(processing, rendering, complete, total, refinementPending),
        viewMode.takeUnless { it in VIEW_PICKER_MODES },
    )
}

/** The label on the view picker's two choices (the gui's `BottomLeftView.viewLabel`, the same two keys). */
fun viewPickerLabel(mode: com.star.proto.FrameViewMode): String =
    localized(if (mode == com.star.proto.FrameViewMode.VIEW_PROCESSED) "ui.view_processed" else "ui.view_original")

/** The two images the picker chooses between (the gui's picker lists the original and the final frame and no other). */
val VIEW_PICKER_MODES = listOf(com.star.proto.FrameViewMode.VIEW_ORIGINAL, com.star.proto.FrameViewMode.VIEW_PROCESSED)

/**
 * The mode picker, "with", the view picker and "frames" (macOS `BottomLeftView`), which sat in the top bar. A choice the frame has no
 * image of is greyed out and does nothing; one it can build (an aligned image, Q3) counts as having it. A tight bar drops the two words,
 * and at its tightest each picker is a drop-down menu.
 */
@Composable
internal fun ModeAndViewPickers(vm: SequenceViewModel, mode: com.star.desktop.domain.InteractionMode) {
    val viewMode by vm.viewMode.collectAsState()
    val current by vm.currentIndex.collectAsState()
    val states by vm.frameStates.collectAsState()
    // Off while the startup horizon painter is up, as the mode menu items are (macOS `modeSwitchingDisabled`).
    val painting by vm.horizonPaintMode.collectAsState()
    val startupPainter by vm.horizonPainterStartup.collectAsState()
    // The images the frame has, fetched again when the frame or what it is doing changes.
    var available by remember { mutableStateOf(setOf(com.star.proto.FrameViewMode.VIEW_ORIGINAL)) }
    LaunchedEffect(current, states[current]) { available = vm.availableViewModes(current).toSet() }
    val level = LocalBottomBarLevel.current
    val modesEnabled = !(painting && startupPainter)
    val modeTag = { it: com.star.desktop.domain.InteractionMode ->
        when (it) {
            com.star.desktop.domain.InteractionMode.EDIT -> "mode.edit"
            com.star.desktop.domain.InteractionMode.SCRUB -> "mode.scrub"
            com.star.desktop.domain.InteractionMode.GRID -> "mode.grid"
        }
    }
    val viewTag = { it: com.star.proto.FrameViewMode -> if (it == com.star.proto.FrameViewMode.VIEW_PROCESSED) "view.final" else "view.original" }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        HoverTip(localized("ui.interaction_mode_help")) {
            if (level < BottomBarLevel.MENUS) {
                com.star.desktop.ui.components.StarPicker(
                    options = com.star.desktop.domain.InteractionMode.entries,
                    selected = mode,
                    label = { localized(it.labelKey) },
                    onSelect = { vm.setMode(it) },
                    enabled = modesEnabled,
                    tag = modeTag,
                )
            } else {
                BottomBarMenu(
                    tag = "mode.menu",
                    current = localized(mode.labelKey),
                    options = com.star.desktop.domain.InteractionMode.entries.map { localized(it.labelKey) },
                    choices = com.star.desktop.domain.InteractionMode.entries.map {
                        BottomBarChoice(modeTag(it), localized(it.labelKey), current = it == mode, enabled = true) { vm.setMode(it) }
                    },
                    enabled = modesEnabled,
                )
            }
        }
        if (level == BottomBarLevel.FULL) Text(localized("ui.with"), color = StarColors.textPrimary, fontSize = 13.sp)
        if (level < BottomBarLevel.MENUS) {
            com.star.desktop.ui.components.StarPicker(
                options = VIEW_PICKER_MODES,
                selected = viewMode, // grid 'Show' may set SUBTRACTION/VALIDATION → no pill highlights (matches old chips)
                label = ::viewPickerLabel,
                onSelect = { vm.setViewMode(it) },
                isEnabled = { it in available },
                tag = viewTag,
            )
        } else {
            BottomBarMenu(
                tag = "view.menu",
                // Grid's "Show" can set a mode the picker does not list, which keeps its own name.
                current = if (viewMode in VIEW_PICKER_MODES) viewPickerLabel(viewMode) else com.star.desktop.domain.ViewModes.longName(viewMode),
                options = VIEW_PICKER_MODES.map { viewPickerLabel(it) },
                choices = VIEW_PICKER_MODES.map {
                    BottomBarChoice(viewTag(it), viewPickerLabel(it), current = it == viewMode, enabled = it in available) { vm.setViewMode(it) }
                },
            )
        }
        if (level == BottomBarLevel.FULL) Text(localized("ui.frames"), color = StarColors.textPrimary, fontSize = 13.sp)
    }
}

/** One option of a tight bar's drop-down menus; [tag] is its id in `gherkin/ui/ids.json`, the same as the picker's. */
private data class BottomBarChoice(val tag: String, val title: String, val current: Boolean, val enabled: Boolean, val select: () -> Unit)

/**
 * A picker as a drop-down menu (the gui's `BottomBarMenu`): closed, a white pill like the picker's with the current choice and a small
 * arrow, as wide as its widest option.
 */
@Composable
private fun BottomBarMenu(tag: String, current: String, options: List<String>, choices: List<BottomBarChoice>, enabled: Boolean = true) {
    var expanded by remember { mutableStateOf(false) }
    val titleWidth = widestWord(options, StarType.body.fontSize, wholeText = true)
    Box {
        Row(
            Modifier
                .alpha(if (enabled) 1f else 0.5f)
                .clip(StarShapes.picker)
                .background(StarColors.white)
                .clickable(enabled = enabled, role = Role.DropdownList) { expanded = true }
                .testTag(tag)
                .padding(horizontal = BOTTOM_BAR_MENU_PADDING, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(BOTTOM_BAR_MENU_ARROW_SPACING),
        ) {
            Text(current, color = Color.Black, style = StarType.body, maxLines = 1, softWrap = false, modifier = Modifier.widthIn(min = titleWidth))
            Text("▾", color = Color.Black, fontSize = 10.sp, textAlign = TextAlign.Center, modifier = Modifier.width(BOTTOM_BAR_MENU_ARROW_WIDTH))
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            choices.forEach { choice ->
                DropdownMenuItem(
                    text = { Text(choice.title, style = StarType.body) },
                    leadingIcon = { Text(if (choice.current) "✓" else "", fontSize = 13.sp) },
                    onClick = { expanded = false; choice.select() },
                    enabled = choice.enabled,
                    modifier = Modifier.testTag(choice.tag).semantics { selected = choice.current },
                )
            }
        }
    }
}

/**
 * "Process Frames" / "Show Progress" and "Render Video" (macOS `ProcessingButtonsView`). The first is one button in two roles: while a
 * run is going it puts the processing screen back, otherwise it opens the settings, where a run is started. Render is on screen only
 * once processing is complete, since there is nothing to render a video from before that, and the first button gives its place up to it.
 */
@Composable
internal fun ProcessingButtons(app: com.star.desktop.ui.app.AppViewModel, vm: SequenceViewModel) {
    val processing by vm.isProcessing.collectAsState()
    val rendering by vm.rendering.collectAsState()
    val states by vm.frameStates.collectAsState()
    val refinementPending by vm.refinementPending.collectAsState()
    val total = vm.frameCount
    val counts = remember(states, total) { com.star.desktop.domain.FrameStateCounts(states, total) }
    val role = com.star.desktop.domain.ProcessingButtonRole.current(processing, rendering, counts, total, refinementPending)
    val layout = com.star.desktop.domain.ProcessingButtonsLayout.current(processing, rendering, counts.complete, total, refinementPending)
    val colors = androidx.compose.material3.ButtonDefaults.buttonColors(containerColor = StarColors.accent)

    // Past `FULL` each button is an icon which says its words, with a tooltip.
    val full = LocalBottomBarLevel.current == BottomBarLevel.FULL
    val padding = if (full) {
        androidx.compose.material3.ButtonDefaults.ContentPadding
    } else {
        PaddingValues(horizontal = BOTTOM_BAR_ICON_BUTTON_PADDING)
    }

    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        if (layout.showsProcess) {
            when (role) {
                com.star.desktop.domain.ProcessingButtonRole.Status -> HoverTip(localized("ui.show_the_processing_status_again")) {
                    androidx.compose.material3.Button(onClick = { vm.reopenProcessingModal() }, colors = colors, contentPadding = padding) {
                        ButtonLabel(full, localized("ui.show_progress"), BottomBarIcon.STATUS)
                    }
                }
                is com.star.desktop.domain.ProcessingButtonRole.Process -> HoverTip(localized("ui.choose_settings_and_process_these_frames")) {
                    androidx.compose.material3.Button(
                        onClick = { app.openSettings() },
                        enabled = role.enabled,
                        colors = colors,
                        contentPadding = padding,
                        modifier = Modifier.testTag("process.frames"),
                    ) { ButtonLabel(full, localized("ui.process_frames"), BottomBarIcon.PROCESS) }
                }
            }
        }
        if (layout.showsRender) {
            val words = localized("ui.render_video")
            val button = @Composable {
                androidx.compose.material3.Button(
                    onClick = { app.openRenderVideo() },
                    enabled = layout.renderEnabled,
                    colors = colors,
                    contentPadding = padding,
                ) { ButtonLabel(full, words, BottomBarIcon.RENDER) }
            }
            // The words are on the button at `FULL`; an icon needs them as its tooltip.
            if (full) button() else HoverTip(words, button)
        }
    }
}

/** A button's label: its [words] at `FULL`, otherwise an [icon] which still says them. */
@Composable
private fun ButtonLabel(full: Boolean, words: String, icon: BottomBarIcon) {
    if (full) Text(words) else BottomBarIconImage(icon, words)
}

/**
 * The frame number (macOS `EditableFrameNumberView`): "frame N", from 0 like every frame number in the app, and a click turns it into
 * a box to type another in. Return goes there if it names a frame; an entry out of range is refused, not clamped, and leaves the box
 * open; Escape or leaving the box puts it back.
 */
@OptIn(androidx.compose.ui.ExperimentalComposeUiApi::class)
@Composable
internal fun EditableFrameNumber(index: Int, count: Int, onSet: (Int) -> Unit) {
    // The level only changes what is drawn, never which composable holds the typing, so it survives a resize.
    val full = LocalBottomBarLevel.current == BottomBarLevel.FULL
    var editing by remember { mutableStateOf(false) }
    var text by remember(index, editing) { mutableStateOf(index.toString()) }
    val focus = remember { androidx.compose.ui.focus.FocusRequester() }

    if (editing) {
        // the box reports "not focused" once before it has ever had the focus, which must not close it
        var hadFocus by remember { mutableStateOf(false) }
        LaunchedEffect(Unit) { focus.requestFocus() }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            if (full) Text(localized("ui.frame_2"), color = StarColors.white, fontSize = 13.sp)
            BasicTextField(
                value = text,
                onValueChange = { text = it.filter(Char::isDigit) },
                singleLine = true,
                textStyle = TextStyle(color = StarColors.white, fontSize = 13.sp),
                cursorBrush = androidx.compose.ui.graphics.SolidColor(StarColors.white),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number, imeAction = ImeAction.Done),
                modifier = Modifier
                    .width(48.dp)
                    .background(StarColors.sidePanel)
                    .padding(horizontal = 4.dp, vertical = 2.dp)
                    .focusRequester(focus)
                    .onFocusChanged { if (it.isFocused) hadFocus = true else if (hadFocus) editing = false }
                    .onPreviewKeyEvent { e ->
                        if (e.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                        when (e.key) {
                            Key.Enter, Key.NumPadEnter -> {
                                FrameNumberInput.parse(text, count)?.let { onSet(it); editing = false }
                                true
                            }
                            Key.Escape -> { editing = false; true }
                            else -> false
                        }
                    },
            )
        }
    } else {
        val words = localized("ui.frame_n_lower", index)
        val frames = localized("ui.n_frames_lower", count)
        HoverTip(if (full) frames else "$words\n$frames") {
            Text(
                if (full) words else "$index",
                color = StarColors.white,
                fontSize = 13.sp,
                modifier = Modifier.clickable { editing = true }.padding(horizontal = 6.dp, vertical = 2.dp)
                    // whatever is drawn, accessibility and the tests read "frame N"
                    .clearAndSetSemantics {
                        this.text = AnnotatedString(words)
                        this.testTag = "frame.number"
                        onClick { editing = true; true }
                    },
            )
        }
    }
}
