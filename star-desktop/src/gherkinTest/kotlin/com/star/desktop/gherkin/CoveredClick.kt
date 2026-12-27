package com.star.desktop.gherkin

import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.test.ComposeUiTest
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.isRoot

/**
 * Whether a full-window clickable layer, a dialog's scrim, is drawn over the first control tagged [id], so that a pointer click on the control
 * would land on the layer. Every dialog that takes pointer input has one, enabled or not, and stays up until the composition that removes it
 * has run, which can be after the click that closed it has returned.
 *
 * A layer counts when it is as big as the window, comes after the control in the semantics tree (drawn over it) and is not part of it. A
 * control inside a dialog comes after that dialog's own scrim, so it is covered only by a dialog above its own.
 */
@OptIn(ExperimentalTestApi::class)
internal fun ComposeUiTest.coveredByScrim(id: String): Boolean {
    val target = onAllNodes(hasTestTag(id)).fetchSemanticsNodes().firstOrNull() ?: return false
    for (root in onAllNodes(isRoot(), useUnmergedTree = true).fetchSemanticsNodes()) {
        var found = false
        fun covered(node: SemanticsNode): Boolean {
            if (node.id == target.id) {
                found = true
                return false // what is inside the control is not over it
            }
            if (found && SemanticsActions.OnClick in node.config && node.size == root.size) return true
            return node.children.any(::covered)
        }
        val result = covered(root)
        if (found) return result
    }
    return false
}
