package com.star.desktop.ui.sequence

import androidx.compose.runtime.Composable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.domain.FrameState
import com.star.desktop.domain.InteractionMode
import com.star.desktop.domain.ProcessingButtonsLayout
import com.star.desktop.i18n.localized
import com.star.desktop.ui.components.widestWord
import com.star.desktop.ui.theme.StarType

// The bar under the frame (mode and view pickers, transport, status and buttons) is always one row [BOTTOM_BAR_HEIGHT] high. It never
// stacks or wraps: its items get shorter level by level, and what still does not fit scrolls sideways. The gui's `BottomBarLayout.swift`
// is the same.

/** How short the bar's items are. Each level keeps what the one before it shortened. */
enum class BottomBarLevel {
    /** Everything in words. */
    FULL,

    /** Status text as numbers and a dot, buttons as icons, "with" / "frames" dropped. */
    COMPACT,

    /** Also without the first / last frame buttons. */
    NO_ENDS,

    /** Also without the fast-skip pair. */
    NO_SKIPS,

    /** The pickers are drop-down menus too. */
    MENUS;

    companion object {
        /** The first level whose needed width fits, [MENUS] when none does (the bar then scrolls). */
        fun level(available: Dp, needed: (BottomBarLevel) -> Dp): BottomBarLevel = entries.firstOrNull { needed(it) <= available } ?: MENUS
    }
}

val LocalBottomBarLevel = staticCompositionLocalOf { BottomBarLevel.FULL }

val BOTTOM_BAR_HEIGHT = 40.dp

/** The least space between the transport and a side that has something in it. */
val BOTTOM_BAR_GAP = 8.dp

/** The text size of the bar's stacked counts. */
val BOTTOM_BAR_COUNT_SIZE = 8.sp
val BOTTOM_BAR_COUNT_LINE_HEIGHT = 10.sp
val BOTTOM_BAR_COUNTS_COLUMN_SPACING = 4.dp

/** The text size of "frame is ...", and of the saving and loading indicator. */
val BOTTOM_BAR_STATE_SIZE = 11.sp
val BOTTOM_BAR_INDICATOR_SIZE = 10.sp

/** The dot that stands for "frame is ..." when tight. */
val BOTTOM_BAR_DOT_SIZE = 10.dp

/**
 * What the bar's width depends on, and nothing else: not the current frame's counts, its state or playback, or the bar would change level
 * while scrubbing or playing. Those texts are measured at their worst case.
 */
data class BottomBarContent(
    val mode: InteractionMode,
    val isRunning: Boolean,
    val buttons: ProcessingButtonsLayout,
    /** The view mode when it is one the view picker does not list: the closed view menu says its name. */
    val unlistedView: com.star.proto.FrameViewMode? = null,
)

/** Stands in for any count the bar shows. */
private const val WORST_NUMBER = 9999

/**
 * The transport as it is drawn when nothing is playing, so that pressing play does not change the level: two 40 wide glyph buttons and, by
 * level, six, four or two 30 wide ones, 2 apart.
 */
fun bottomBarTransportWidth(level: BottomBarLevel): Dp = when {
    level < BottomBarLevel.NO_ENDS -> 274.dp
    level < BottomBarLevel.NO_SKIPS -> 210.dp
    else -> 146.dp
}
private val SPACING = 8.dp

/** The closed drop-down menus of a tight bar: the arrow, its room, and the pill's padding beside them. */
val BOTTOM_BAR_MENU_ARROW_WIDTH = 10.dp
val BOTTOM_BAR_MENU_ARROW_SPACING = 4.dp
val BOTTOM_BAR_MENU_PADDING = 10.dp

/** An icon button when tight: the icon, and as much room beside it as the button's least width (58) leaves. */
val BOTTOM_BAR_BUTTON_ICON = 18.dp
val BOTTOM_BAR_ICON_BUTTON_PADDING = 12.dp
private val ICON_BUTTON_WIDTH = 58.dp

private fun sum(widths: List<Dp>): Dp = widths.fold(0.dp) { a, b -> a + b } + SPACING * (widths.size - 1).coerceAtLeast(0)

/** The width the whole row needs at [level]. */
@Composable
fun bottomBarWidth(content: BottomBarContent, level: BottomBarLevel): Dp = bottomBarLeftWidth(level, content.unlistedView) + bottomBarTransportWidth(level) + rightWidth(content, level) + BOTTOM_BAR_GAP * 2

/** The saving and loading indicator's reserved room: its icon and a number. */
@Composable
fun bottomBarSavingSlotWidth(): Dp = 14.dp + 2.dp + text("$WORST_NUMBER", size = BOTTOM_BAR_INDICATOR_SIZE)

/** The fixed room of "frame is ..." at `FULL`: a run goes through every state, otherwise a frame is complete or not. */
@Composable
fun bottomBarStateSlotWidth(isRunning: Boolean): Dp {
    val states = if (isRunning) {
        com.star.proto.FrameProcessingState.entries.filter { it != com.star.proto.FrameProcessingState.UNRECOGNIZED }
    } else {
        listOf(com.star.proto.FrameProcessingState.FPS_COMPLETE, com.star.proto.FrameProcessingState.FPS_UNPROCESSED)
    }
    return text(*states.map { localized("ui.frame_is_state", FrameState.message(it)) }.toTypedArray(), size = BOTTOM_BAR_STATE_SIZE)
}

/** The room of the two columns of outlier counts. */
@Composable
fun bottomBarCountsSlotWidth(level: BottomBarLevel): Dp {
    @Composable
    fun column(vararg keys: String): Dp {
        val words = if (level == BottomBarLevel.FULL) keys.map { localized(it, WORST_NUMBER) } else listOf("$WORST_NUMBER")
        return text(*words.toTypedArray(), size = BOTTOM_BAR_COUNT_SIZE)
    }
    return column("ui.n_will_remove", "ui.n_will_keep") + BOTTOM_BAR_COUNTS_COLUMN_SPACING + column("ui.n_undecided", "ui.n_in_trash")
}

@Composable
private fun text(vararg texts: String, size: androidx.compose.ui.unit.TextUnit = 13.sp): Dp = widestWord(texts.toList(), size, wholeText = true)

/** How wide a tight bar's closed menu is when the widest it may say is one of [titles] (`BottomBarMenu`). */
@Composable
fun bottomBarMenuWidth(titles: List<String>): Dp =
    text(*titles.toTypedArray(), size = StarType.body.fontSize) + BOTTOM_BAR_MENU_ARROW_SPACING + BOTTOM_BAR_MENU_ARROW_WIDTH + BOTTOM_BAR_MENU_PADDING * 2

@Composable
internal fun bottomBarLeftWidth(level: BottomBarLevel, unlistedView: com.star.proto.FrameViewMode?): Dp {
    val modeNames = InteractionMode.entries.map { localized(it.labelKey) }
    val viewNames = VIEW_PICKER_MODES.map { viewPickerLabel(it) }
    if (level == BottomBarLevel.MENUS) {
        val unlisted = listOfNotNull(unlistedView?.let { com.star.desktop.domain.ViewModes.longName(it) })
        return sum(listOf(bottomBarMenuWidth(modeNames), bottomBarMenuWidth(viewNames + unlisted)))
    }
    val optionPadding = 20.dp
    val modes = sum(modeNames.map { text(it, size = StarType.body.fontSize) + optionPadding })
    val views = sum(viewNames.map { text(it, size = StarType.body.fontSize) + optionPadding })
    if (level != BottomBarLevel.FULL) return sum(listOf(modes, views))
    return sum(listOf(modes, text(localized("ui.with")), views, text(localized("ui.frames"))))
}

@Composable
private fun rightWidth(content: BottomBarContent, level: BottomBarLevel): Dp {
    val n = WORST_NUMBER
    val full = level == BottomBarLevel.FULL
    val pieces = mutableListOf<Dp>()
    val frameNumber = text(if (full) localized("ui.frame_n_lower", n) else "$n") + 12.dp
    val filmstrip = 26.dp
    if (content.mode != InteractionMode.EDIT) {
        if (content.isRunning) pieces += statusWidth(if (full) localized("ui.processing_n_more_frames", n) else "$n")
        return sum(pieces + frameNumber + filmstrip)
    }
    val buttonPadding = 48.dp
    if (content.buttons.showsProcess) {
        pieces += if (full) text(localized("ui.process_frames"), localized("ui.show_progress"), size = 14.sp) + buttonPadding else ICON_BUTTON_WIDTH
    }
    if (content.buttons.showsRender) {
        pieces += if (full) text(localized("ui.render_video"), size = 14.sp) + buttonPadding else ICON_BUTTON_WIDTH
    }
    if (content.isRunning) pieces += statusWidth(if (full) localized("ui.n_frames_processing", n) else "$n")
    pieces += bottomBarSavingSlotWidth()
    pieces += if (full) bottomBarStateSlotWidth(content.isRunning) else BOTTOM_BAR_DOT_SIZE
    pieces += bottomBarCountsSlotWidth(level)
    pieces += frameNumber
    pieces += filmstrip + 4.dp + 26.dp // the filmstrip toggle and the gear
    return sum(pieces)
}

/** The spinner, the words and the Stop / Resume button. */
@Composable
private fun statusWidth(words: String): Dp =
    16.dp + SPACING + text(words, size = 12.sp) + SPACING + text(localized("ui.stop"), localized("ui.resume"), size = 12.sp) + 16.dp

/** Where the parts of a row of width [width] start: the row is wider than [minWidth] only when its parts are. */
data class BottomBarPlacement(val width: Int, val transportX: Int, val rightX: Int)

/**
 * The left part leading, the right one trailing, and the transport centred on the whole width while neither side reaches it, otherwise
 * moved just far enough not to overlap.
 */
fun bottomBarPlacement(minWidth: Int, left: Int, transport: Int, right: Int, gap: Int): BottomBarPlacement {
    val leftEdge = if (left > 0) left + gap else 0
    val rightEdge = if (right > 0) right + gap else 0
    val width = maxOf(minWidth, leftEdge + transport + rightEdge)
    val transportX = ((width - transport) / 2).coerceAtLeast(leftEdge).coerceAtMost(width - rightEdge - transport)
    return BottomBarPlacement(width, transportX, width - right)
}

/** The three parts of the bar in one row. One composition at every width, so nothing in it is recreated as the window is resized. */
@Composable
fun BottomBarRow(modifier: Modifier, left: @Composable () -> Unit, transport: @Composable () -> Unit, right: @Composable () -> Unit) {
    Layout(contents = listOf(left, transport, right), modifier = modifier) { (lefts, transports, rights), constraints ->
        val height = BOTTOM_BAR_HEIGHT.roundToPx()
        val loose = Constraints(maxHeight = height)
        val parts = listOf(lefts, transports, rights).map { group -> group.map { it.measure(loose) } }
        val widths = parts.map { group -> group.maxOfOrNull { it.width } ?: 0 }
        val placement = bottomBarPlacement(constraints.minWidth, widths[0], widths[1], widths[2], BOTTOM_BAR_GAP.roundToPx())
        layout(placement.width, height) {
            listOf(0, placement.transportX, placement.rightX).forEachIndexed { i, x ->
                parts[i].forEach { it.placeRelative(x, (height - it.height) / 2) }
            }
        }
    }
}
