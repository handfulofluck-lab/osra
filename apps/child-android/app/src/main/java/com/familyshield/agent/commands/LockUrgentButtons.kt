package com.familyshield.agent.commands

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.familyshield.agent.R
import com.familyshield.agent.ui.theme.OsraTheme

/** Where the three fixed buttons of Lock's page stand: rows from top to bottom, 0 = parent, 1 = emergency call, 2 = SOS. */
internal object LockUrgentButtonsPolicy {
    val STACKED = listOf(listOf(0), listOf(1), listOf(2))
    val SOS_BELOW = listOf(listOf(0, 1), listOf(2))
    val ONE_ROW = listOf(listOf(0, 1, 2))

    /**
     * One above the other. If that takes more than half of the page, SOS keeps its whole row and the other two share one.
     * On a phone that lies on its side all three stand in one row, if they can. No word is ever broken for it.
     * [heightOf] = how high the buttons are in such rows, [wordsFit] = every word stands whole in its button.
     */
    fun rows(
        pageWidth: Int, pageHeight: Int, heightOf: (List<List<Int>>) -> Int, wordsFit: (List<List<Int>>) -> Boolean,
    ): List<List<Int>> = when {
        pageWidth > pageHeight && wordsFit(ONE_ROW) -> ONE_ROW
        pageWidth <= pageHeight && heightOf(STACKED) * 2 <= pageHeight -> STACKED
        wordsFit(SOS_BELOW) -> SOS_BELOW
        else -> STACKED
    }
}

/**
 * "Call a parent", "Emergency call" and SOS, fixed at the bottom of Lock's page. They don't scroll with the rest, so
 * the child finds them at once, also with the largest text and with many allowed apps.
 */
@Composable
internal fun LockUrgentButtons(pageHeight: Dp, onCallParent: () -> Unit, onEmergencyCall: () -> Unit, onSendSos: () -> Unit) {
    val palette = OsraTheme.LocalOsraPalette.current
    Layout(
        content = {
            UrgentButton(stringResource(R.string.c02_call_parent), palette.raised, onCallParent)
            UrgentButton(stringResource(R.string.lock_emergency_call), palette.card, onEmergencyCall)
            UrgentButton(stringResource(R.string.c02_send_sos_row), palette.raised, onSendSos)
        },
        modifier = Modifier.fillMaxWidth(),
    ) { buttons, constraints ->
        val gap = 8.dp.roundToPx()
        val width = constraints.maxWidth
        fun widthIn(row: List<Int>) = (width - gap * (row.size - 1)) / row.size
        fun heightOf(row: List<Int>) = row.maxOf { buttons[it].maxIntrinsicHeight(widthIn(row)) }
        val rows = LockUrgentButtonsPolicy.rows(
            width, pageHeight.roundToPx(),
            heightOf = { all -> all.sumOf(::heightOf) + gap * (all.size - 1) },
            wordsFit = { all -> all.all { row -> row.all { buttons[it].minIntrinsicWidth(0) <= widthIn(row) } } },
        )
        val placed = rows.map { row ->
            val height = heightOf(row)
            row.map { buttons[it].measure(constraints.copy(minWidth = widthIn(row), maxWidth = widthIn(row), minHeight = height, maxHeight = height)) }
        }
        layout(width, placed.sumOf { it.first().height } + gap * (rows.size - 1)) {
            var y = 0
            placed.forEach { row ->
                row.forEachIndexed { i, button -> button.placeRelative(i * (button.width + gap), y) }
                y += row.first().height + gap
            }
        }
    }
}

@Composable
private fun UrgentButton(label: String, color: Color, onClick: () -> Unit) {
    val palette = OsraTheme.LocalOsraPalette.current
    OutlinedButton(
        onClick = onClick,
        modifier = Modifier.heightIn(min = 48.dp),
        shape = RoundedCornerShape(OsraTheme.LocalOsraRadii.current.control),
        border = BorderStroke(1.dp, palette.border),
        colors = ButtonDefaults.outlinedButtonColors(containerColor = color, contentColor = palette.ink),
        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelLarge.copy(textDirection = TextDirection.Unspecified),
            textAlign = TextAlign.Center,
        )
    }
}
