package com.star.desktop.domain

import com.star.desktop.i18n.localized

/**
 * Which frames a multi-frame outlier edit touches (macOS `MultiSelectionType`). [indices] maps the
 * choice to an inclusive [start, end] frame range given the current frame, frame count, and N.
 * [labelKey] is the catalogue entry for the choice's name (`multi_selection.<case>`).
 */
enum class MultiFrameRange(private val labelKey: String) {
    ALL("multi_selection.all"),
    ALL_AFTER("multi_selection.allAfter"),
    ALL_BEFORE("multi_selection.allBefore"),
    SOME_AFTER("multi_selection.someAfter"),
    SOME_BEFORE("multi_selection.someBefore");

    val label: String get() = localized(labelKey)

    /** The choice's name in the gui's enum (`allAfter`), the tail of its catalogue key and of the id a UI test finds its row by. */
    val key: String get() = labelKey.substringAfter('.')

    val needsCount: Boolean get() = this == SOME_AFTER || this == SOME_BEFORE

    fun indices(current: Int, count: Int, n: Int): Pair<Int, Int> = when (this) {
        ALL -> 0 to (count - 1)
        ALL_AFTER -> current to (count - 1)
        ALL_BEFORE -> 0 to current
        SOME_AFTER -> current to (current + n).coerceAtMost(count - 1)
        SOME_BEFORE -> (current - n).coerceAtLeast(0) to current
    }

    /** How many frames the choice touches. */
    fun frameCount(current: Int, count: Int, n: Int): Int = indices(current, count, n).let { (s, e) -> (e - s + 1).coerceAtLeast(0) }

    /**
     * The sentence that says what an action will do to the frames of this choice, as macOS's sheets show under the choices: [keys] are
     * the action's sentences for all frames, from here to the end and from the start to here. The choices with a count the user types
     * have no sentence.
     */
    fun summary(keys: MultiSummary, current: Int, count: Int): String? = when (this) {
        ALL -> localized(keys.allKey, count)
        ALL_AFTER -> localized(keys.afterKey, frameCount(current, count, 0), current)
        ALL_BEFORE -> localized(keys.beforeKey, frameCount(current, count, 0), current)
        SOME_AFTER, SOME_BEFORE -> null
    }
}

/** The sheets' sentences, one set per action. The keys are written out so that i18n/client_parity.py sees each one. */
enum class MultiSummary(val allKey: String, val afterKey: String, val beforeKey: String) {
    OVERLAP_PAINT("ui.overlap.paint.all", "ui.overlap.paint.after", "ui.overlap.paint.before"),
    OVERLAP_CLEAR("ui.overlap.clear.all", "ui.overlap.clear.after", "ui.overlap.clear.before"),
    AREA_REMOVE("ui.area.remove.all", "ui.area.remove.after", "ui.area.remove.before"),
    AREA_KEEP("ui.area.keep.all", "ui.area.keep.after", "ui.area.keep.before"),
    AREA_REMOVE_OVERLAPS("ui.area.remove_overlaps.all", "ui.area.remove_overlaps.after", "ui.area.remove_overlaps.before"),
    AREA_KEEP_OVERLAPS("ui.area.keep_overlaps.all", "ui.area.keep_overlaps.after", "ui.area.keep_overlaps.before"),
}
