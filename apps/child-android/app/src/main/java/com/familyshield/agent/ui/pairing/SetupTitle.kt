package com.familyshield.agent.ui.pairing

import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.isSpecified

private const val STEP_PERCENT = 5
private const val SMALLEST_PERCENT = 60

/**
 * The largest share of the title's size, in steps of 5 %, at which its longest word fits on one line. It tries
 * sizes instead of dividing widths, because from Android 14 large text does not grow evenly with the size.
 */
internal fun setupTitleScale(availableWidth: Float, longestWordAt: (Float) -> Float): Float =
    (100 downTo SMALLEST_PERCENT step STEP_PERCENT)
        .map { it / 100f }
        .firstOrNull { longestWordAt(it) <= availableWidth }
        ?: (SMALLEST_PERCENT / 100f)

private fun TextStyle.scaled(scale: Float): TextStyle =
    if (scale == 1f) {
        this
    } else {
        copy(
            fontSize = if (fontSize.isSpecified) fontSize * scale else fontSize,
            lineHeight = if (lineHeight.isSpecified) lineHeight * scale else lineHeight,
        )
    }

/** The title of a setup page. It gets a little smaller where its longest word would otherwise be split. */
@Composable
internal fun SetupTitle(
    text: String,
    style: TextStyle,
    color: Color,
    modifier: Modifier = Modifier,
    textAlign: TextAlign? = null,
    maxLines: Int = Int.MAX_VALUE,
    overflow: TextOverflow = TextOverflow.Clip,
) {
    BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
        val measurer = rememberTextMeasurer()
        val density = LocalDensity.current
        val width = constraints.maxWidth
        val fitted = remember(text, style, width, density, measurer) {
            style.scaled(
                setupTitleScale(width.toFloat()) { scale ->
                    measurer.measure(text, style.scaled(scale)).multiParagraph.minIntrinsicWidth
                },
            )
        }
        Text(
            text = text,
            style = fitted,
            color = color,
            textAlign = textAlign,
            maxLines = maxLines,
            overflow = overflow,
            // On the text itself, so that a screen reader hears "heading" together with the words.
            modifier = modifier.fillMaxWidth(),
        )
    }
}
