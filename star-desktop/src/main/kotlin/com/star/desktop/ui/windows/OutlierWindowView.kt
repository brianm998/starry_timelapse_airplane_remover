package com.star.desktop.ui.windows

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Checkbox
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.isCtrlPressed
import androidx.compose.ui.input.pointer.isMetaPressed
import androidx.compose.ui.input.pointer.isPrimaryPressed
import androidx.compose.ui.input.pointer.isShiftPressed
import androidx.compose.ui.input.pointer.onPointerEvent
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import com.star.desktop.ui.components.widestWord
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.domain.OutlierDecisions
import com.star.desktop.domain.OutlierTable
import com.star.desktop.i18n.localized
import com.star.desktop.ui.sequence.SequenceViewModel
import com.star.desktop.ui.sequence.edit.OutlierOverlay
import com.star.proto.OutlierGroup
import com.star.desktop.ui.theme.StarColors
import com.star.proto.OutlierFeatureRow
import com.star.proto.RemoveReason
import com.star.desktop.ui.components.StarIndeterminateBar

/** The outlier window's title, "Outliers for frame N": the frame its table lists (an Information click's, else the one being looked at). */
fun outlierWindowTitle(listedFrame: Int?, looking: Int): String = localized("ui.outliers_for_frame", listedFrame ?: looking)

private val DECISION_WIDTH = 80.dp
private val SIZE_WIDTH = 80.dp
private val COLUMN_WIDTH = 120.dp

/** The ids the window lists: the ones an Information click named, else every large group of the frame it is showing (so a new frame re-lists). */
internal fun outlierWindowGroupIds(named: List<Int>?, groups: List<OutlierGroup>): List<Int> =
    named ?: groups.filter(OutlierOverlay::isLarge).map { it.id }

/**
 * The outlier window (macOS `OutlierWindowView` / `OutlierGroupTable`): a table of outlier groups with the decision-tree values behind
 * the classifier's choices. It lists the groups an Information click or box named (or, opened from the menu, those of the frame being
 * looked at); the headers sort it, rows select (one, several with Ctrl/Cmd or Shift) and the selected groups are drawn selected on the
 * frame, and a chooser picks which of the optional columns show.
 */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun OutlierWindowView(vm: SequenceViewModel) {
    val current by vm.restingIndex.collectAsState()
    val info by vm.infoRows.collectAsState()
    val windowFrame = info?.frameIndex ?: current
    val fvm = remember(windowFrame) { vm.frameVMFor(windowFrame) }
    LaunchedEffect(windowFrame) { fvm.load() }
    // Without this the highlight would outlast the window (macOS clears it when the table disappears).
    DisposableEffect(Unit) { onDispose { vm.outlierWindowClosed() } }

    val groups by fvm.groups.collectAsState()
    val decisions by fvm.decisions.collectAsState()
    val selection by fvm.selection.collectAsState()
    val chosenColumns by vm.outlierColumns.collectAsState()

    // The groups listed: the ones named, or all the frame has that are a thing of their own on screen (the small ones are drawn in
    // masks, and tabulating thousands of specks tells nobody anything).
    val wantedIds = remember(info, groups) { outlierWindowGroupIds(info?.groupIds, groups) }
    var features by remember(windowFrame) { mutableStateOf<Map<Int, OutlierFeatureRow>?>(null) }
    LaunchedEffect(windowFrame, wantedIds) {
        features = null
        features = vm.outlierFeatures(windowFrame, wantedIds)
    }

    val rows = remember(features, groups, wantedIds, info) {
        val loaded = features ?: return@remember null
        val bySize = (info?.trashed.orEmpty() + groups).associateBy { it.id }
        wantedIds.mapNotNull { id ->
            val g = bySize[id] ?: return@mapNotNull null
            val f = loaded[id]
            OutlierTable.Row(id, g.size, f?.featuresMap ?: emptyMap(), f?.classification ?: 0.0)
        }
    }

    var sort by remember { mutableStateOf(OutlierTable.defaultSort) }
    val sorted = remember(rows, sort, decisions) {
        rows?.let { OutlierTable.sorted(it, sort) { id -> decisions[id] ?: RemoveReason.RR_UNDECIDED } }
    }
    var anchor by remember(windowFrame) { mutableStateOf<Int?>(null) }
    var chooserOpen by remember { mutableStateOf(false) }
    val visible = remember(chosenColumns) { OutlierTable.visible(chosenColumns) }

    Column(Modifier.fillMaxSize().background(StarColors.appBackground).padding(8.dp)) {
    Row(Modifier.weight(1f).fillMaxWidth()) {
        Column(Modifier.weight(1f).fillMaxHeight()) {
            Text(
                localized("ui.info_about_n_outlier_groups", sorted?.size ?: 0),
                color = StarColors.textPrimary, fontWeight = FontWeight.SemiBold, fontSize = 13.sp,
                modifier = Modifier.padding(bottom = 6.dp).testTag("outlier.window.count"),
            )
            when {
                sorted == null -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(localized("ui.loading_outliers_for_this_frame"), color = StarColors.textSecondary, fontSize = 12.sp)
                    StarIndeterminateBar(Modifier.weight(1f), color = StarColors.white, trackColor = StarColors.cellDefault)
                }
                sorted.isEmpty() -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text(localized("ui.no_outlier_groups_process_in_selective_mode"), color = StarColors.textDisabled, fontSize = 12.sp)
                }
                else -> {
                    val widths = outlierColumnWidths(visible)
                    val tableWidth = widths.decision + widths.size + widths.column * visible.size
                    Box(Modifier.fillMaxSize().horizontalScroll(rememberScrollState())) {
                        Column(Modifier.width(tableWidth).fillMaxHeight()) {
                            Row(Modifier.fillMaxWidth().background(StarColors.sidePanel).padding(vertical = 6.dp)) {
                                Header(localized("ui.remove"), OutlierTable.DECISION, sort, widths.decision) { sort = OutlierTable.clicked(sort, it) }
                                Header(localized("ui.size"), OutlierTable.SIZE, sort, widths.size) { sort = OutlierTable.clicked(sort, it) }
                                for (c in visible) Header(localized(c.labelKey), c.key, sort, widths.column) { sort = OutlierTable.clicked(sort, it) }
                            }
                            val order = sorted.map { it.groupId }
                            LazyColumn(Modifier.fillMaxWidth().weight(1f)) {
                                items(sorted, key = { it.groupId }) { row ->
                                    val reason = decisions[row.groupId] ?: RemoveReason.RR_UNDECIDED
                                    Row(
                                        Modifier
                                            .fillMaxWidth()
                                            .background(if (row.groupId in selection) StarColors.cellSelected else StarColors.appBackground)
                                            .onPointerEvent(PointerEventType.Press) { ev ->
                                                if (!ev.buttons.isPrimaryPressed) return@onPointerEvent
                                                val m = ev.keyboardModifiers
                                                val next = OutlierTable.click(
                                                    OutlierTable.Selection(selection, anchor), order, row.groupId,
                                                    toggle = m.isCtrlPressed || m.isMetaPressed, extend = m.isShiftPressed,
                                                )
                                                anchor = next.anchor
                                                fvm.selectGroups(next.ids)
                                            }
                                            .padding(vertical = 4.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        // A trashed group has no decision to change: the daemon decides members only.
                                        DecisionCell(reason, widths.decision) { if (groups.any { it.id == row.groupId }) fvm.toggle(row.groupId) }
                                        Cell("${row.size}", widths.size)
                                        for (c in visible) {
                                            val v = OutlierTable.value(row, c)
                                            Cell(if (c.source == OutlierTable.Source.ID) "${row.groupId}" else OutlierTable.formatG(v), widths.column)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if (chooserOpen) {
            ColumnChooser(vm, chosenColumns, onClose = { chooserOpen = false })
        } else {
            Text("«", color = StarColors.textSecondary, fontSize = 16.sp, modifier = Modifier.clickable { chooserOpen = true }.padding(horizontal = 6.dp))
        }
    }
    OutlierLinesPanel(vm, windowFrame, selection, groups)
    }
}

/** The table's column widths: each the constant it was, or more when a heading has a word (with the sort arrow after it) that does not fit. */
internal class OutlierColumnWidths(val decision: Dp, val size: Dp, val column: Dp)

@Composable
internal fun outlierColumnWidths(visible: List<OutlierTable.Column>): OutlierColumnWidths {
    // The arrow is joined to the heading's last word by a no-break space, so it never ends up alone on a line; a cell has 6dp of padding each side.
    @Composable fun need(labels: List<String>) = widestWord(labels.map { it + SORT_ARROW }, 11.sp, FontWeight.SemiBold) + 12.dp
    return OutlierColumnWidths(
        decision = maxOf(DECISION_WIDTH, need(listOf(localized("ui.remove")))),
        size = maxOf(SIZE_WIDTH, need(listOf(localized("ui.size")))),
        column = maxOf(COLUMN_WIDTH, need(visible.map { localized(it.labelKey) })),
    )
}

private const val SORT_ARROW = "\u00A0▲"

/** A column heading: its words wrap at spaces onto a second line in a narrow column, never inside a word (the column is as wide as its widest word). */
@Composable
internal fun Header(text: String, key: String, sort: OutlierTable.Sort, width: Dp, onClick: (String) -> Unit) {
    val arrow = if (sort.key == key) (if (sort.ascending) "\u00A0▲" else "\u00A0▼") else ""
    Text(
        text + arrow,
        color = StarColors.textSecondary, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, maxLines = 2,
        modifier = Modifier.width(width).clickable { onClick(key) }.padding(horizontal = 6.dp),
    )
}

@Composable
private fun Cell(text: String, width: Dp) {
    Text(text, color = StarColors.textPrimary, fontSize = 11.sp, maxLines = 1, modifier = Modifier.width(width).padding(horizontal = 6.dp))
}

/** The group's decision as the glyphs the right panel counts them with; clicking it toggles keep and remove. */
@Composable
private fun DecisionCell(reason: RemoveReason, width: Dp, onToggle: () -> Unit) {
    val (glyph, color) = when (OutlierDecisions.willRemove(reason)) {
        true -> "✕" to StarColors.red
        false -> "✓" to StarColors.green
        null -> "?" to StarColors.orange
    }
    Text(glyph, color = color, fontSize = 13.sp, modifier = Modifier.width(width).clickable(onClick = onToggle).padding(horizontal = 6.dp))
}

/** The panel that picks which optional columns show (macOS "Select which columns to show"). */
@Composable
private fun ColumnChooser(vm: SequenceViewModel, chosen: Set<String>, onClose: () -> Unit) {
    Column(Modifier.width(columnChooserWidth()).fillMaxHeight().padding(start = 8.dp)) {
        ColumnChooserTop(onClose, onAll = { vm.setAllOutlierColumns(true) }, onNone = { vm.setAllOutlierColumns(false) })
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
            for (c in OutlierTable.columns) {
                ColumnChooserRow(localized(c.labelKey), c.key in chosen) { vm.setOutlierColumn(c.key, it) }
            }
        }
    }
}

/**
 * The chooser's width: 240dp, or more for the longest column name, which is a single identifier-like word with no space to wrap at. It is a
 * check box (48dp), the name, and the 8dp the chooser is inset by on the left.
 */
@Composable
internal fun columnChooserWidth(): Dp = maxOf(240.dp, widestWord(OutlierTable.columns.map { localized(it.labelKey) }, 11.sp, wholeText = true) + 48.dp + 8.dp + 4.dp)

/** The chooser's title and its two buttons: each takes half the row, and a label that does not fit on one line wraps at its spaces. */
@Composable
internal fun ColumnChooserTop(onClose: () -> Unit, onAll: () -> Unit, onNone: () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("»", color = StarColors.textSecondary, fontSize = 16.sp, modifier = Modifier.clickable(onClick = onClose).padding(horizontal = 4.dp))
        Text(localized("ui.select_which_columns_to_show"), color = StarColors.textPrimary, fontSize = 12.sp, modifier = Modifier.weight(1f))
    }
    Row(Modifier.padding(vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        OutlinedButton(onClick = onAll, modifier = Modifier.weight(1f)) { Text(localized("ui.select_all"), fontSize = 11.sp, textAlign = androidx.compose.ui.text.style.TextAlign.Center) }
        OutlinedButton(onClick = onNone, modifier = Modifier.weight(1f)) { Text(localized("ui.clear_all"), fontSize = 11.sp, textAlign = androidx.compose.ui.text.style.TextAlign.Center) }
    }
}

@Composable
internal fun ColumnChooserRow(label: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().clickable { onChange(!checked) }, verticalAlignment = Alignment.CenterVertically) {
        Checkbox(checked = checked, onCheckedChange = onChange)
        Text(label, color = StarColors.textPrimary, fontSize = 11.sp, modifier = Modifier.weight(1f))
    }
}
