package com.star.desktop.ui.dialogs

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.star.desktop.domain.HorizonSave
import com.star.desktop.domain.HorizonSubmissionDialogModel
import com.star.desktop.domain.HorizonSubmissionPrompt
import com.star.desktop.i18n.localized
import com.star.desktop.ui.theme.StarColors
import com.star.proto.HorizonSubmissionPrecision
import kotlin.math.roundToInt

/**
 * The offer to send a corrected horizon (macOS `HorizonSubmissionPromptView`). Esc is "Not now"; Return does nothing, so a stray key
 * never sends anything, and a click outside does nothing either.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun HorizonSubmissionPromptDialog(model: HorizonSubmissionDialogModel) {
    LaunchedEffect(model) { model.appear() }
    PromptCard(
        onScrimClick = null, onDefaultAction = {},
        // while the follow-up shows, Esc belongs to it
        onEscape = { if (!model.askingPrecision) model.notNow() },
        maxWidth = 620.dp,
    ) {
        Column(
            Modifier.width(572.dp).heightIn(max = 640.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            val count = model.horizonCount
            Text(
                if (count > 1) localized("ui.horizon_submission.title_many", count) else localized("ui.horizon_submission.title"),
                color = StarColors.textPrimary, fontWeight = FontWeight.SemiBold, fontSize = 18.sp,
            )
            if (count > 1) {
                Text(
                    localized("ui.horizon_submission.set_explanation", count), color = StarColors.textPrimary, fontSize = 13.sp,
                    modifier = Modifier.testTag("horizon_submission.set_explanation"),
                )
            }
            HorizonSubmissionPreview(model, Modifier.fillMaxWidth().height(200.dp).testTag("horizon_submission.preview"))

            Words(localized(if (count > 1) "ui.horizon_submission.precision_question_many" else "ui.horizon_submission.precision_question"))
            Row(horizontalArrangement = Arrangement.spacedBy(20.dp)) {
                Choice(
                    localized("ui.horizon_submission.exact"),
                    model.precision == HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_EXACT,
                    "horizon_submission.precision.exact",
                ) { model.precision = HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_EXACT }
                Choice(
                    localized("ui.horizon_submission.approximate"),
                    model.precision == HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_APPROXIMATE,
                    "horizon_submission.precision.approximate",
                ) { model.precision = HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_APPROXIMATE }
            }
            if (model.precision == HorizonSubmissionPrecision.HORIZON_SUBMISSION_PRECISION_APPROXIMATE) {
                Text(
                    localized("ui.horizon_submission.ground_instruction"), color = StarColors.yellow, fontSize = 13.sp,
                    modifier = Modifier.testTag("horizon_submission.instruction"),
                )
                OutlinedButton(onClick = model::backToPainting, modifier = Modifier.testTag("horizon_submission.back")) {
                    Text(localized("ui.horizon_submission.back_to_painting"))
                }
            }

            Words(localized("ui.horizon_submission.tags"))
            FlowRow(horizontalArrangement = Arrangement.spacedBy(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                for (tag in HorizonSubmissionPrompt.tags) {
                    Check(localized("ui.horizon_submission.tag.$tag"), tag in model.tags, "horizon_submission.tag.${tag}") { model.toggle(tag) }
                }
            }

            if (model.isStationary) {
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Words(localized("ui.horizon_submission.extra_frames"))
                    for (count in HorizonSubmissionPrompt.extraFrameChoices) {
                        Choice("$count", model.extraFrames == count, "horizon_submission.extra.${count}") { model.extraFrames = count }
                    }
                }
                Check(localized("ui.horizon_submission.full_resolution"), model.fullResolution, "horizon_submission.full_resolution") {
                    model.fullResolution = !model.fullResolution
                }
            }

            Text(
                when (val estimate = model.estimate) {
                    HorizonSubmissionDialogModel.Estimate.Estimating -> localized("ui.horizon_submission.estimating")
                    is HorizonSubmissionDialogModel.Estimate.Ready -> localized(
                        "ui.horizon_submission.estimate", estimate.size.frames, HorizonSubmissionPrompt.sizeText(estimate.size.bytes),
                    )
                    is HorizonSubmissionDialogModel.Estimate.Failed -> localized("ui.horizon_submission.estimate_failed", estimate.reason)
                },
                color = StarColors.textSecondary, fontSize = 13.sp, modifier = Modifier.testTag("horizon_submission.estimate"),
            )
            Text(
                localized("ui.horizon_submission.licence"), color = StarColors.textPrimary, fontSize = 13.sp,
                modifier = Modifier.testTag("horizon_submission.licence"),
            )
        }
        Row(
            Modifier.fillMaxWidth().padding(top = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.End),
        ) {
            OutlinedButton(onClick = model::notNow, modifier = Modifier.testTag("horizon_submission.not_now")) {
                Text(localized("ui.horizon_submission.not_now"))
            }
            Button(
                onClick = model::send, modifier = Modifier.testTag("horizon_submission.send"),
                colors = ButtonDefaults.buttonColors(containerColor = StarColors.accent),
            ) {
                val count = model.horizonCount
                Text(if (count > 1) localized("ui.horizon_submission.send_many", count) else localized("ui.horizon_submission.send"))
            }
        }
    }
    if (model.askingPrecision) PrecisionQuestion(model)
}

/** Send with no precision chosen: asks it directly. Return does nothing, Esc cancels only this question. */
@Composable
private fun PrecisionQuestion(model: HorizonSubmissionDialogModel) {
    PromptCard(onScrimClick = null, onDefaultAction = {}, onEscape = model::cancelPrecisionQuestion) {
        Text(localized("ui.horizon_submission.precision_needed.title"), color = StarColors.textPrimary, fontWeight = FontWeight.SemiBold, fontSize = 18.sp)
        Text(
            localized(
                if (model.horizonCount > 1) "ui.horizon_submission.precision_needed.message_many"
                else "ui.horizon_submission.precision_needed.message",
            ),
            color = StarColors.textSecondary, fontSize = 13.sp,
        )
        Row(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.End)) {
            OutlinedButton(onClick = model::cancelPrecisionQuestion, modifier = Modifier.testTag("horizon_submission.precision_needed.cancel")) {
                Text(localized("ui.cancel"))
            }
            OutlinedButton(onClick = model::answerPrecisionApproximate, modifier = Modifier.testTag("horizon_submission.precision_needed.approximate")) {
                Text(localized("ui.horizon_submission.approximate"))
            }
            Button(
                onClick = model::answerPrecisionExact, modifier = Modifier.testTag("horizon_submission.precision_needed.exact"),
                colors = ButtonDefaults.buttonColors(containerColor = StarColors.accent),
            ) { Text(localized("ui.horizon_submission.exact")) }
        }
    }
}

@Composable
private fun Words(text: String) = Text(text, color = StarColors.textPrimary, fontSize = 13.sp)

@Composable
private fun Choice(title: String, selected: Boolean, tag: String, select: () -> Unit) {
    Row(
        Modifier.testTag(tag).selectable(selected = selected, role = Role.RadioButton, onClick = select),
        horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        RadioButton(selected = selected, onClick = null)
        Words(title)
    }
}

@Composable
private fun Check(title: String, checked: Boolean, tag: String, toggle: () -> Unit) {
    Row(
        Modifier.testTag(tag).toggleable(value = checked, role = Role.Checkbox, onValueChange = { toggle() }),
        horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        Checkbox(checked = checked, onCheckedChange = null)
        Words(title)
    }
}

/** The picture's place in [space], drawn as large as it allows. */
internal fun fittedPreview(width: Int, height: Int, space: Size): Rect {
    if (width <= 0 || height <= 0) return Rect.Zero
    val scale = minOf(space.width / width, space.height / height)
    val size = Size(width * scale, height * scale)
    return Rect(Offset((space.width - size.width) / 2, (space.height - size.height) / 2), size)
}

/** The saved line scaled into [rect], broken where a column has no horizon (-1). */
internal fun previewPath(save: HorizonSave, rect: Rect): Path {
    val path = Path()
    if (save.width <= 0 || save.height <= 0) return path
    var drawing = false
    save.line.forEachIndexed { x, y ->
        if (y < 0) {
            drawing = false
        } else {
            val px = rect.left + x * rect.width / save.width
            val py = rect.top + y * rect.height / save.height
            if (drawing) path.lineTo(px, py) else path.moveTo(px, py)
            drawing = true
        }
    }
    return path
}

/** The frame with the saved horizon drawn over it. */
@Composable
private fun HorizonSubmissionPreview(model: HorizonSubmissionDialogModel, modifier: Modifier) {
    val save = model.request.preview
    val image = model.preview
    Canvas(modifier) {
        val rect = fittedPreview(save.width, save.height, size)
        if (image != null) {
            drawImage(
                image = image,
                dstOffset = IntOffset(rect.left.roundToInt(), rect.top.roundToInt()),
                dstSize = IntSize(rect.width.roundToInt(), rect.height.roundToInt()),
            )
        } else {
            drawRect(Color(0xFF262626), rect.topLeft, rect.size)
        }
        drawPath(previewPath(save, rect), Color.Green, style = Stroke(width = 2f))
    }
}
