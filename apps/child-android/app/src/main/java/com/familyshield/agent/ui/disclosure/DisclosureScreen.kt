package com.familyshield.agent.ui.disclosure

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.dp
import com.familyshield.agent.ui.theme.OsraTheme
import com.familyshield.agent.ui.theme.OsraTokens

/** Words for [DisclosureScreen], resolved from Android resources by the activity. */
data class DisclosureCopy(
    val title: String,
    val intro: String,
    val points: List<String>,
    val closing: String?,
    /** Speaks to whoever holds the phone: often the parent, not the child (Karim, 23 Dec). Null where nothing is asked. */
    val whoAgrees: String?,
    val agree: String,
    val notNow: String,
    /** Direction of the intro, points and closing, for words that may not be in the phone's language. */
    val wordsDirection: TextDirection = TextDirection.Unspecified,
)

/** From this text size both buttons scroll after the text, so they never squeeze it off a small screen. */
internal const val DISCLOSURE_SCROLL_BUTTONS_FONT_SCALE = 1.5f

internal fun disclosureButtonsScroll(fontScale: Float): Boolean = fontScale >= DISCLOSURE_SCROLL_BUTTONS_FONT_SCALE

/**
 * The one prominent-disclosure layout (#442). Both choices always sit together, in the same place, so neither is
 * easier to find than the other.
 */
@Composable
fun DisclosureScreen(
    copy: DisclosureCopy,
    onAgree: () -> Unit,
    onNotNow: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val buttonsScroll = disclosureButtonsScroll(LocalDensity.current.fontScale)
    Column(
        modifier = modifier
            .fillMaxSize()
            .background(palette.page)
            .systemBarsPadding()
            .padding(horizontal = OsraTokens.spaces.lg, vertical = OsraTokens.spaces.md),
        verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.md),
    ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.md),
        ) {
            Paragraph(
                text = copy.title,
                style = MaterialTheme.typography.headlineSmall,
                color = palette.ink,
                modifier = Modifier.semantics { heading() },
            )
            Paragraph(copy.intro, MaterialTheme.typography.bodyLarge, palette.ink, direction = copy.wordsDirection)
            copy.points.forEach { point ->
                Row(horizontalArrangement = Arrangement.spacedBy(OsraTokens.spaces.sm)) {
                    Box(
                        modifier = Modifier
                            .padding(top = 9.dp)
                            .size(6.dp)
                            .clip(CircleShape)
                            .background(palette.primary),
                    )
                    Paragraph(point, MaterialTheme.typography.bodyLarge, palette.ink, Modifier.weight(1f), copy.wordsDirection)
                }
            }
            copy.closing?.let {
                Paragraph(it, MaterialTheme.typography.bodyLarge, palette.ink, direction = copy.wordsDirection)
            }
            copy.whoAgrees?.let { Paragraph(it, MaterialTheme.typography.bodyLarge, palette.ink) }
            if (buttonsScroll) Choices(copy, onAgree, onNotNow)
        }
        if (!buttonsScroll) Choices(copy, onAgree, onNotNow)
    }
}

@Composable
private fun Paragraph(
    text: String,
    style: TextStyle,
    color: Color,
    modifier: Modifier = Modifier,
    direction: TextDirection = TextDirection.Unspecified,
) {
    Text(
        text = text,
        style = style.copy(textDirection = direction),
        color = color,
        modifier = modifier.fillMaxWidth(),
    )
}

@Composable
private fun Choices(copy: DisclosureCopy, onAgree: () -> Unit, onNotNow: () -> Unit) {
    val palette = OsraTheme.LocalOsraPalette.current
    val shape = RoundedCornerShape(OsraTheme.LocalOsraRadii.current.control)
    val size = Modifier
        .fillMaxWidth()
        .defaultMinSize(minHeight = OsraTokens.sizes.primaryButtonHeight)
    val label = MaterialTheme.typography.labelLarge.copy(textDirection = TextDirection.Unspecified)
    Column(verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.sm)) {
        Button(
            onClick = onAgree,
            modifier = size,
            shape = shape,
            colors = ButtonDefaults.buttonColors(containerColor = palette.primary, contentColor = palette.onPrimary),
        ) {
            Text(text = copy.agree, style = label, textAlign = TextAlign.Center)
        }
        OutlinedButton(
            onClick = onNotNow,
            modifier = size,
            shape = shape,
            colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.primary),
        ) {
            Text(text = copy.notNow, style = label, textAlign = TextAlign.Center)
        }
    }
}
