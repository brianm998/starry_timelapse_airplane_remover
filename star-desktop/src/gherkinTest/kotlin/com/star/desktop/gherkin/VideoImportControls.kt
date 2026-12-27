package com.star.desktop.gherkin

import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import com.star.desktop.i18n.localized

/**
 * Whether the video import dialog has had the probe's answer: it then shows the disk estimate, or why there is none. Until then the rows below
 * may still move, and the answer may still set the "extract in the background" box.
 */
@OptIn(ExperimentalTestApi::class)
internal fun ComposeUiTest.videoProbeAnswered(): Boolean {
    val gap = "\u0001"
    val estimate = Regex(localized("ui.video_import_disk_usage", gap, gap, gap, gap).split(gap).joinToString(".*") { Regex.escape(it) })
    val unknown = localized("ui.video_import_disk_unknown")
    val says = SemanticsMatcher("says what the video probe found") { node ->
        node.config.getOrNull(SemanticsProperties.Text).orEmpty().any { it.text == unknown || estimate.matches(it.text) }
    }
    return onAllNodes(says, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
}

/**
 * Whether the dialog's "extract in the background" box is on. Read from the checkbox itself: it is a control of its own inside the tagged row,
 * whose node does not carry its state.
 */
@OptIn(ExperimentalTestApi::class)
internal fun ComposeUiTest.videoBackgroundOn(): Boolean =
    onAllNodes(
        SemanticsMatcher.keyIsDefined(SemanticsProperties.ToggleableState) and hasAnyAncestor(hasTestTag("videoimport.background")),
        useUnmergedTree = true,
    ).fetchSemanticsNodes().single().config[SemanticsProperties.ToggleableState] == ToggleableState.On
