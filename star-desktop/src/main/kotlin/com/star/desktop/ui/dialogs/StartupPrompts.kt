package com.star.desktop.ui.dialogs

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import com.star.desktop.domain.FieldInput
import com.star.desktop.ui.components.ArtImage
import com.star.desktop.ui.components.StarArt
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.ui.layout.ContentScale
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.Checkbox
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.TextStyle
import com.star.desktop.domain.KeypointDivisor
import com.star.desktop.domain.KeypointDivisorDraft
import com.star.desktop.ui.components.modalScrim
import com.star.desktop.ui.components.HoverTip
import com.star.desktop.ui.components.resourcePainter
import com.star.proto.KeypointDivisorAdvice
import kotlin.math.abs
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.ui.components.defaultAction
import com.star.desktop.ui.app.AppViewModel
import com.star.desktop.ui.app.StartupStep
import com.star.desktop.ui.theme.StarColors
import com.star.desktop.ui.theme.StarShapes
import com.star.proto.CleanMethod
import com.star.desktop.i18n.localized

/**
 * New-source startup prompts (macOS `StartupView`): a small state machine asking about the
 * sequence (horizon? camera moving? paint horizon yourself? what to remove?) before processing.
 * Each prompt also exposes an "Advanced" gear that jumps straight to the full Processing Settings.
 */
@Composable
fun StartupPrompts(app: AppViewModel, step: StartupStep) {
    // Held here, outside the card, so the Speed vs. Sharpness modal is a scrim over the whole window rather than a child laid out inside the card.
    var showSpeedModal by remember { mutableStateOf(false) }
    // Loaded here, above the per-step card, so the next question is drawn with the picture already in it and its answer buttons do not move.
    val firstFrame = rememberFirstFrame(app.openSessionId) { app.framePicture(0, com.star.proto.FrameViewMode.VIEW_ORIGINAL) }
    Box(Modifier.fillMaxSize()) {
        androidx.compose.runtime.key(step) { StartupCard {
            when (step) {
                StartupStep.HORIZON -> HorizonPrompt(app, firstFrame)
                StartupStep.MOVING -> MovingPrompt(app, firstFrame)
                StartupStep.SELECT_HORIZON -> SelectHorizonPrompt(app)
                StartupStep.SELECT_MOVING_HORIZONS -> SelectMovingHorizonsPrompt(app)
                StartupStep.REMOVAL -> RemovalPrompt(app) { showSpeedModal = true }
            }
        } }
        if (showSpeedModal && step == StartupStep.REMOVAL) KeypointDivisorModal(app) { showSpeedModal = false }
    }
}

@Composable
private fun StartupCard(content: @Composable () -> Unit) {
    val keyboardNavigated = remember { mutableStateOf(false) }
    // Modal: no scrim-dismiss — the user answers (or hits "Advanced"/"Close" on the removal step).
    Box(
        Modifier.fillMaxSize().background(StarColors.scrim).onPreviewKeyEvent {
            if (it.type == KeyEventType.KeyDown) keyboardNavigated.value = true
            false
        },
        contentAlignment = Alignment.Center,
    ) {
      androidx.compose.runtime.CompositionLocalProvider(LocalKeyboardNavigated provides keyboardNavigated) {
        Column(
            Modifier
                .widthIn(min = 420.dp, max = 780.dp)
                .clip(StarShapes.card)
                .background(StarColors.prefsCard)
                .verticalScroll(rememberScrollState())
                .padding(28.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) { content() }
      }
    }
}

/** One answer drawn as a picture over its word; the tables below drive the three question prompts and their tests. */
internal data class StartupPictureChoice(val tag: String, val art: StarArt, val labelKey: String)

/** Does this video include a horizon? [No, Yes] */
internal val HORIZON_CHOICES = listOf(
    StartupPictureChoice("startup.horizon.no", StarArt.ART_SKY_ONLY, "ui.no"),
    StartupPictureChoice("startup.horizon.yes", StarArt.ART_SKY_AND_GROUND, "ui.yes"),
)

/** Was the camera moving? [Static, Moving] */
internal val CAMERA_CHOICES = listOf(
    StartupPictureChoice("startup.moving.static", StarArt.ART_CAMERA_STATIC, "ui.static"),
    StartupPictureChoice("startup.moving.moving", StarArt.ART_CAMERA_MOVING, "ui.moving"),
)

/** Select the horizon yourself? [No, Yes] */
internal val SELECT_HORIZON_CHOICES = listOf(
    StartupPictureChoice("startup.selecthorizon.no", StarArt.ART_HORIZON_AUTO, "ui.no"),
    StartupPictureChoice("startup.selecthorizon.yes", StarArt.ART_HORIZON_BRUSH, "ui.yes"),
)

/** Hover always outlines a choice; focus does so only after a key was pressed, so no answer looks pre-selected on appear. */
internal fun pictureChoiceOutlineVisible(hovered: Boolean, focused: Boolean, keyboardNavigated: Boolean): Boolean =
    hovered || (focused && keyboardNavigated)

/** Set by the startup card when a key is pressed while a question is showing. */
internal val LocalKeyboardNavigated = androidx.compose.runtime.compositionLocalOf { mutableStateOf(false) }

/** The picture-over-word button. The test tag sits on the clickable column, which the UI features click. */
@Composable
internal fun PictureChoice(choice: StartupPictureChoice, onClick: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    val hovered by source.collectIsHoveredAsState()
    val focused by source.collectIsFocusedAsState()
    val outline = if (pictureChoiceOutlineVisible(hovered, focused, LocalKeyboardNavigated.current.value)) Color.White else Color.Transparent
    Column(
        Modifier
            .clip(StarShapes.card)
            .hoverable(source)
            .clickable(interactionSource = source, indication = null, role = Role.Button, onClick = onClick)
            .border(2.dp, outline, StarShapes.card)
            .padding(8.dp)
            .testTag(choice.tag),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        ArtImage(choice.art)
        Text(localized(choice.labelKey), color = StarColors.textPrimary, fontSize = 20.sp)
    }
}

/** The footage's own first frame for the sequence [key], or null until it is there: while frame 0 is not extracted yet, asks again each second. */
@Composable
internal fun rememberFirstFrame(key: Any?, load: suspend () -> ImageBitmap?): ImageBitmap? {
    var picture by remember(key) { mutableStateOf<ImageBitmap?>(null) }
    LaunchedEffect(key) {
        while (picture == null) {
            picture = load()
            if (picture == null) kotlinx.coroutines.delay(1000)
        }
    }
    return picture
}

/** The first frame, 320 dp wide; nothing while there is none. */
@Composable
private fun FirstFrame(picture: ImageBitmap?) {
    picture?.let {
        androidx.compose.foundation.Image(
            bitmap = it,
            contentDescription = null,
            modifier = Modifier.width(320.dp).clip(RoundedCornerShape(6.dp)).testTag("startup.firstframe"),
            contentScale = androidx.compose.ui.layout.ContentScale.FillWidth,
        )
    }
}

@Composable
private fun HorizonPrompt(app: AppViewModel, firstFrame: ImageBitmap?) {
    Title(localized("ui.does_this_video_include_a_horizon"))
    FirstFrame(firstFrame)
    AnswerRow(advanced = { app.startupOpenAdvanced() }) {
        PictureChoice(HORIZON_CHOICES[0]) { app.startupAnswerHorizon(false) }
        PictureChoice(HORIZON_CHOICES[1]) { app.startupAnswerHorizon(true) }
    }
}

@Composable
private fun MovingPrompt(app: AppViewModel, firstFrame: ImageBitmap?) {
    Title(localized("ui.was_the_camera_moving_during_this_video"))
    Title(localized("ui.or"), small = true)
    Title(localized("ui.was_it_stationary_on_a_tripod_the_entire"))
    FirstFrame(firstFrame)
    AnswerRow(back = { app.startupGoBack(StartupStep.MOVING) }, advanced = { app.startupOpenAdvanced() }) {
        PictureChoice(CAMERA_CHOICES[0]) { app.startupAnswerMoving(false) }
        PictureChoice(CAMERA_CHOICES[1]) { app.startupAnswerMoving(true) }
    }
}

@Composable
private fun SelectHorizonPrompt(app: AppViewModel) {
    Title(localized("ui.do_you_want_to_select_the_horizon_yourself"))
    Body(localized("ui.star_allows_you_to_tell_it_where_the_horizon"))
    AnswerRow(back = { app.startupGoBack(StartupStep.SELECT_HORIZON) }) {
        PictureChoice(SELECT_HORIZON_CHOICES[0]) { app.startupAnswerSelectHorizon(false) }
        PictureChoice(SELECT_HORIZON_CHOICES[1]) { app.startupAnswerSelectHorizon(true) }
    }
}

/**
 * Moving-video variant (macOS `SelectMovingHorizonsView`): the user picks how many evenly-spaced
 * frames to paint a horizon for. "Yes" steps through each in the painter; "No" goes to removal.
 */
@Composable
private fun SelectMovingHorizonsPrompt(app: AppViewModel) {
    val maxCount = app.startupFrameCount()
    var count by remember { mutableStateOf(app.preferredHorizonCount()) }

    Title(localized("ui.do_you_want_to_select_the_horizons_yourself"))
    Body(localized("ui.star_allows_you_to_tell_it_where_the_horizon_2"))
    ArtImage(StarArt.ART_HORIZON_KEYFRAMES)
    Row(Modifier.fillMaxWidth().padding(top = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        BackButton { app.startupGoBack(StartupStep.SELECT_MOVING_HORIZONS) }
        Spacer(Modifier.weight(1f))
        SecondaryButton(localized("ui.no"), "startup.selectmovinghorizons.no") { app.startupAnswerSelectHorizon(false) }
        Spacer(Modifier.width(28.dp))
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            // every step records the preference: only a user change reaches this callback
            Stepper(localized(if (count == 1) "ui.define_n_horizons_one" else "ui.define_n_horizons", count), count, 1, maxCount) {
                count = it
                app.recordHorizonCount(it)
            }
            PrimaryButton(localized(if (count == 1) "ui.select_n_horizons_one" else "ui.select_n_horizons", count)) { app.startMovingHorizonStartupFlow(count) }
        }
        Spacer(Modifier.weight(1f))
    }
}

internal const val CLEANUP_MODE_TILE = 64
internal const val CLEANUP_AUTO_SELECTIVE_TILE = 40
internal const val CLEANUP_GROUND_ALIGNMENT_TILE = 48
internal val CLEANUP_GROUND_ALIGNMENT_ART = StarArt.ART_GROUND_ALIGNMENT

/** The tile beside a Speed vs. Sharpness preset's name; none for a divisor that is not one of the three. */
internal fun presetArt(divisor: Double): StarArt? = when {
    KeypointDivisor.matches(divisor, 1.0) -> StarArt.ART_PRESET_BEST_QUALITY
    KeypointDivisor.matches(divisor, 1.5) -> StarArt.ART_PRESET_BEST_BALANCE
    KeypointDivisor.matches(divisor, 2.0) -> StarArt.ART_PRESET_FASTEST
    else -> null
}

/** The tile for a clean method's row (automatic with auto-selective is the switch's tile). */
internal fun cleanupTile(method: CleanMethod): StarArt = when (method) {
    CleanMethod.CLEAN_SELECTIVE -> StarArt.ART_MODE_SELECTIVE
    CleanMethod.CLEAN_AUTOMATIC_TRUE -> StarArt.ART_MODE_AUTO_SELECTIVE
    else -> StarArt.ART_MODE_AUTOMATIC
}

/**
 * [content] with [art] drawn at the start of it, up to [side] dp wide and no taller than [content] is.
 * The tile never adds to the row's height (the sheet already runs to the bottom of a 768 pt screen):
 * it shrinks, aspect kept, when the text beside it is shorter than [side].
 */
@Composable
private fun WithTile(art: StarArt, side: Int, alignment: Alignment, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Box(modifier) {
        Box(Modifier.padding(start = (side + 10).dp)) { content() }
        Box(Modifier.matchParentSize()) {
            Image(
                painter = resourcePainter(art.resourcePath),
                contentDescription = null,
                contentScale = ContentScale.Fit,
                alignment = alignment,
                modifier = Modifier.width(side.dp).fillMaxHeight(),
            )
        }
    }
}

@Composable
private fun RemovalPrompt(app: AppViewModel, onOpenSpeedModal: () -> Unit) {
    var selective by remember { mutableStateOf(false) }
    var autoSelective by remember { mutableStateOf(false) }
    var groundAlignment by remember { mutableStateOf(true) }
    val cleanMethod = when {
        selective -> CleanMethod.CLEAN_SELECTIVE
        autoSelective -> CleanMethod.CLEAN_AUTOMATIC_TRUE
        else -> CleanMethod.CLEAN_AUTOMATIC
    }

    // Return is the Start Processing button, as in the gui, where it is the sheet's default button.
    Column(
        Modifier.fillMaxWidth().defaultAction({ app.startupStartProcessing(cleanMethod, allowEarthAlignment = groundAlignment) }),
        verticalArrangement = Arrangement.spacedBy(14.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        // Back is the first row (macOS `RemovalView`): beside Start it sat in the Dock's zone on a 768pt screen.
        Row(Modifier.fillMaxWidth()) { BackButton { app.startupGoBack(StartupStep.REMOVAL) } }
        Title(localized("ui.startup_mode_title"))
        HorizontalDivider(color = StarColors.cellDefault)
        ModeChoice(cleanupTile(CleanMethod.CLEAN_AUTOMATIC), localized("ui.startup_mode_automatic"), localized("ui.startup_mode_automatic_desc"), !selective, "startup.removal.automatic") { selective = false }
        if (!selective) {
            WithTile(cleanupTile(CleanMethod.CLEAN_AUTOMATIC_TRUE), CLEANUP_AUTO_SELECTIVE_TILE, Alignment.CenterStart, Modifier.padding(start = 34.dp)) {
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    ToggleRow(localized("ui.startup_auto_selective_toggle"), autoSelective, "startup.removal.autoselective") { autoSelective = it }
                    Body(localized("ui.startup_auto_selective_desc"))
                }
            }
        }
        ModeChoice(cleanupTile(CleanMethod.CLEAN_SELECTIVE), localized("ui.startup_mode_selective"), localized("ui.startup_mode_selective_desc"), selective, "startup.removal.selective") { selective = true }
        HorizontalDivider(color = StarColors.cellDefault)
        WithTile(CLEANUP_GROUND_ALIGNMENT_ART, CLEANUP_GROUND_ALIGNMENT_TILE, Alignment.CenterStart) {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                ToggleRow(localized("ui.startup_ground_alignment_toggle"), groundAlignment, "startup.removal.groundalignment") { groundAlignment = it }
                Body(localized("ui.startup_ground_alignment_desc"))
            }
        }
        HorizontalDivider(color = StarColors.cellDefault)
        KeypointDivisorSummaryRow(app, onOpenSpeedModal)
        HorizontalDivider(color = StarColors.cellDefault)
        AnswerRow(advanced = { app.startupOpenAdvanced() }) {
            SecondaryButton(localized("ui.close")) { app.dismissStartup() }
            PrimaryButton(localized("ui.start_processing"), "startup.removal.start") { app.startupStartProcessing(cleanMethod, allowEarthAlignment = groundAlignment) }
        }
    }
}

/**
 * The cleanup dialog's one-line "Speed vs. Sharpness": the title, what is in effect and a Change button (macOS `KeypointDivisorSummaryRow`).
 * Change opens the modal ([KeypointDivisorModal]).
 */
@Composable
private fun KeypointDivisorSummaryRow(app: AppViewModel, onUpdate: () -> Unit) {
    val session by app.sessions.session.collectAsState()
    KeypointDivisorSummaryRow(session?.config?.alignmentKeypointDetectionDivisor?.takeIf { it > 0.0 } ?: 1.0, onUpdate)
}

/** The row itself, over a value; `internal` so a test can draw it without an [AppViewModel]. The button says Change: the modal it opens has its own Update. */
@Composable
internal fun KeypointDivisorSummaryRow(divisor: Double, onUpdate: () -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(localized("ui.speed_vs_sharpness"), color = StarColors.textPrimary, fontSize = 18.sp)
        Text(KeypointDivisor.summaryLabel(divisor), color = StarColors.textSecondary, fontSize = 15.sp, modifier = Modifier.testTag("startup.removal.speed.value"))
        Spacer(Modifier.weight(1f))
        PrimaryButton(localized("ui.change"), "startup.removal.speed.update", onUpdate)
    }
}

/** [SpeedSharpnessDialog] over the session's current value, with the machine's advice asked for when it opens (fresh: it depends on settings that move it). */
@Composable
private fun KeypointDivisorModal(app: AppViewModel, onClose: () -> Unit) {
    val divisor = app.sessions.session.value?.config?.alignmentKeypointDetectionDivisor?.takeIf { it > 0.0 } ?: 1.0
    var advice by remember { mutableStateOf<KeypointDivisorAdvice?>(null) }
    LaunchedEffect(Unit) { advice = app.keypointAdvice() }
    SpeedSharpnessDialog(initial = divisor, advice = advice, onCancel = onClose, onUpdate = { app.setKeypointDivisor(it); onClose() })
}

/**
 * The full "Speed vs. Sharpness" choice (macOS `KeypointDivisorStartupView`): how much smaller than the frame the alignment step looks for
 * stars, which on a large sequence decides whether the run goes at a sensible speed or crawls. It edits a draft of [initial]: Update hands the
 * draft to [onUpdate] (a typed custom value included, applied on every keystroke), Cancel hands nothing over, so the value stays as it was.
 * Knows nothing of the app, so it can be driven on its own.
 */
@Composable
fun SpeedSharpnessDialog(initial: Double, advice: KeypointDivisorAdvice?, onCancel: () -> Unit, onUpdate: (Double) -> Unit) {
    val draft = remember { KeypointDivisorDraft(initial) }
    var divisor by remember { mutableStateOf(initial) }
    var customText by remember { mutableStateOf(KeypointDivisor.format(initial)) }
    var customFocused by remember { mutableStateOf(false) }
    // Follow the value when a preset moved it, but never while the field is being typed into: that would rewrite the text under the cursor.
    LaunchedEffect(divisor) { if (!customFocused) customText = KeypointDivisor.format(divisor) }

    // Return is the dialog's Update, and Esc its Cancel; the dialog sits over the cleanup dialog, so Return must not reach Start Processing.
    Box(
        Modifier.fillMaxSize().background(StarColors.scrim).modalScrim()
            .defaultAction({ onUpdate(draft.committed()) }, onEscape = onCancel),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            Modifier
                .widthIn(min = 420.dp, max = 600.dp)
                .clip(StarShapes.card)
                .background(StarColors.prefsCard)
                .verticalScroll(rememberScrollState())
                .padding(28.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Title(localized("ui.speed_vs_sharpness"))
            Body(KeypointDivisor.explanation(advice))
            ArtImage(StarArt.ART_SETTING_KEYPOINT_SIZE, Modifier.align(Alignment.CenterHorizontally))
            for (preset in KeypointDivisor.presets) {
                Column(verticalArrangement = Arrangement.spacedBy(1.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Checkbox(
                            checked = KeypointDivisor.matches(divisor, preset.divisor),
                            // Exclusive: checking one selects it, and unchecking the checked one does nothing.
                            onCheckedChange = { if (it) { draft.choose(preset.divisor); divisor = draft.current } },
                        )
                        presetArt(preset.divisor)?.let { ArtImage(it) }
                        Text(localized(preset.nameKey), color = StarColors.textPrimary, fontSize = 15.sp)
                        Text(KeypointDivisor.format(preset.divisor), color = StarColors.textDisabled, fontSize = 15.sp)
                        if (KeypointDivisor.isRecommended(advice, preset.divisor)) {
                            Text(
                                localized("ui.recommended"), color = Color.White, fontSize = 11.sp,
                                modifier = Modifier.clip(RoundedCornerShape(50)).background(StarColors.accent.copy(alpha = 0.7f)).padding(horizontal = 6.dp, vertical = 1.dp),
                            )
                        }
                    }
                    Text(localized(preset.blurbKey), color = StarColors.textSecondary, fontSize = 11.sp, modifier = Modifier.padding(start = 88.dp))
                }
            }
            val customIsWrong = KeypointDivisor.parse(customText) == null
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(localized("ui.or_use"), color = StarColors.textSecondary, fontSize = 15.sp)
                BasicTextField(
                    value = customText,
                    onValueChange = { text ->
                        customText = text
                        // Applied on every keystroke: every prefix of a number being typed is itself a number.
                        draft.typed(text)
                        if (abs(draft.current - divisor) >= 0.0001) divisor = draft.current
                    },
                    singleLine = true,
                    textStyle = TextStyle(color = StarColors.white, fontSize = 13.sp),
                    cursorBrush = SolidColor(StarColors.white),
                    modifier = Modifier
                        .width(70.dp)
                        .background(StarColors.sidePanel)
                        .border(1.dp, if (customIsWrong) StarColors.red else StarColors.cellDefault)
                        .padding(horizontal = 6.dp, vertical = 4.dp)
                        .onFocusChanged { customFocused = it.isFocused },
                )
                Text(localized("ui.any_number_from_1_to_8_1_is_full_size_2_is"), color = StarColors.textDisabled, fontSize = 11.sp)
            }
            if (customIsWrong) {
                Text(
                    localized("ui.enter_a_number_from_a_to_b", FieldInput.bound(1.0), FieldInput.bound(KeypointDivisor.MAX)),
                    color = StarColors.red, fontSize = 11.sp,
                )
            }
            if (KeypointDivisor.isTooHigh(divisor)) {
                Text(localized("ui.keypoint_too_high", KeypointDivisor.format(divisor)), color = StarColors.yellow, fontSize = 13.sp)
            }
            Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                SecondaryButton(localized("ui.cancel"), "startup.speed.cancel") { onCancel() }
                Spacer(Modifier.weight(1f))
                PrimaryButton(localized("ui.update"), "startup.speed.update") { onUpdate(draft.committed()) }
            }
        }
    }
}

// ---- shared pieces ----

@Composable
private fun Title(text: String, small: Boolean = false) {
    Text(
        text,
        color = StarColors.textPrimary,
        fontWeight = FontWeight.SemiBold,
        fontSize = if (small) 18.sp else 22.sp,
        modifier = Modifier.fillMaxWidth(),
    )
}

@Composable
private fun Body(text: String) {
    Text(text, color = StarColors.textSecondary, fontSize = 13.sp, modifier = Modifier.fillMaxWidth())
}

/**
 * Centered answer buttons, with an optional "Back" pinned to the left and an optional
 * "Advanced" gear pinned to the right (macOS layout).
 */
@Composable
private fun AnswerRow(back: (() -> Unit)? = null, advanced: (() -> Unit)? = null, buttons: @Composable () -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(top = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (back != null) BackButton(back)
        Spacer(Modifier.weight(1f))
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) { buttons() }
        Spacer(Modifier.weight(1f))
        if (advanced != null) AdvancedButton(advanced)
    }
}

/**
 * Subdued "go to the previous question" control, shown on every startup screen after the first
 * (macOS `StartupBackButton`). Lets the user correct an earlier answer without restarting.
 */
@Composable
private fun BackButton(onClick: () -> Unit) {
    Row(
        Modifier.clip(StarShapes.card).clickable(onClick = onClick).padding(horizontal = 4.dp, vertical = 4.dp).testTag("startup.back"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Text("‹", color = StarColors.textPrimary, fontSize = 20.sp)
        Text(localized("ui.back"), color = StarColors.textPrimary, fontSize = 15.sp)
    }
}

@Composable
private fun PrimaryButton(text: String, tag: String? = null, onClick: () -> Unit) {
    Button(onClick = onClick, modifier = tag?.let { Modifier.testTag(it) } ?: Modifier, colors = ButtonDefaults.buttonColors(containerColor = StarColors.accent)) {
        Text(text, color = Color.White)
    }
}

@Composable
private fun SecondaryButton(text: String, tag: String? = null, onClick: () -> Unit) {
    OutlinedButton(onClick = onClick, modifier = tag?.let { Modifier.testTag(it) } ?: Modifier) { Text(text) }
}

@Composable
private fun AdvancedButton(onClick: () -> Unit) {
    HoverTip(localized("ui.show_advanced_settings")) {
        Column(
            Modifier.clip(StarShapes.card).clickable(onClick = onClick).padding(horizontal = 8.dp, vertical = 4.dp).testTag("startup.advanced"),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text("⚙", color = StarColors.textSecondary, fontSize = 30.sp)
            Text(localized("ui.advanced"), color = StarColors.textSecondary, fontSize = 11.sp)
        }
    }
}

/** Minus/value/plus count control (macOS `Stepper`), clamped to [min]..[max]. */
@Composable
private fun Stepper(label: String, value: Int, min: Int, max: Int, onChange: (Int) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(label, color = StarColors.textPrimary, fontSize = 16.sp)
        OutlinedButton(onClick = { onChange(value - 1) }, enabled = value > min) { Text("−") }
        OutlinedButton(onClick = { onChange(value + 1) }, enabled = value < max) { Text("+") }
    }
}

@Composable
private fun ToggleRow(label: String, value: Boolean, tag: String, onChange: (Boolean) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Switch(checked = value, onCheckedChange = onChange, modifier = Modifier.testTag(tag))
        Text(label, color = StarColors.textPrimary, fontSize = 14.sp)
    }
}

@Composable
private fun ModeChoice(art: StarArt, title: String, description: String, selected: Boolean, tag: String, onSelect: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().selectable(selected = selected, role = Role.RadioButton, onClick = onSelect).testTag(tag).padding(vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        RadioButton(selected = selected, onClick = null)
        WithTile(art, CLEANUP_MODE_TILE, Alignment.TopStart) {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(title, color = StarColors.textPrimary, fontSize = 17.sp)
                Body(description)
            }
        }
    }
}
