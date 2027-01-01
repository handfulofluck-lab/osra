package com.familyshield.agent.ui.disclosure

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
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
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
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
    val privacyPolicy: String,
    /** Speaks to whoever holds the phone: often the parent, not the child (Karim, 23 Dec). */
    val whoAgrees: String,
    val agree: String,
    val notNow: String,
    val names: String? = null,
    val paragraphs: List<String> = emptyList(),
)

/**
 * True when the part with the line for parents and both buttons would take more than a third of the screen. It then
 * scrolls after the text, so it never squeezes the text off a small screen or at a large text size.
 */
internal fun disclosureFooterScrolls(footerHeight: Int, screenHeight: Int): Boolean = footerHeight * 3 > screenHeight

/**
 * The one prominent-disclosure layout (#442). Both choices always sit together, in the same place, so neither is
 * easier to find than the other. The line that says who may agree stands right above them, so it is in view whenever
 * they are (UI/UX Bureau, 23 Dec).
 */
@Composable
fun DisclosureScreen(
    copy: DisclosureCopy,
    onAgree: () -> Unit,
    onNotNow: () -> Unit,
    onPrivacyPolicy: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val configuration = LocalConfiguration.current
    var footerScrolls by remember(configuration) { mutableStateOf(false) }
    var screenHeight by remember(configuration) { mutableIntStateOf(0) }
    Column(
        modifier = modifier
            .fillMaxSize()
            .background(palette.page)
            .systemBarsPadding()
            .onSizeChanged { screenHeight = it.height }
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
            Paragraph(copy.intro, MaterialTheme.typography.bodyLarge, palette.ink)
            copy.names?.let { Paragraph(it, MaterialTheme.typography.bodyLarge, palette.ink) }
            copy.points.forEach { point ->
                Row(horizontalArrangement = Arrangement.spacedBy(OsraTokens.spaces.sm)) {
                    Box(
                        modifier = Modifier
                            .padding(top = 9.dp)
                            .size(6.dp)
                            .clip(CircleShape)
                            .background(palette.primary),
                    )
                    Paragraph(point, MaterialTheme.typography.bodyLarge, palette.ink, Modifier.weight(1f))
                }
            }
            copy.paragraphs.forEach { Paragraph(it, MaterialTheme.typography.bodyLarge, palette.ink) }
            copy.closing?.let { Paragraph(it, MaterialTheme.typography.bodyLarge, palette.ink) }
            TextButton(
                onClick = onPrivacyPolicy,
                modifier = Modifier.defaultMinSize(minHeight = 48.dp),
                // The button's own round corners cut letters off a label of two or more lines.
                shape = RectangleShape,
                contentPadding = PaddingValues(0.dp),
                colors = ButtonDefaults.textButtonColors(contentColor = palette.primary),
            ) {
                Text(
                    text = copy.privacyPolicy,
                    style = MaterialTheme.typography.bodyLarge.copy(
                        textDirection = TextDirection.Unspecified,
                        textDecoration = TextDecoration.Underline,
                    ),
                )
            }
            if (footerScrolls) Footer(copy, onAgree, onNotNow)
        }
        if (!footerScrolls) {
            var footerHeight by remember(configuration) { mutableIntStateOf(0) }
            Footer(copy, onAgree, onNotNow, Modifier.onSizeChanged { footerHeight = it.height })
            LaunchedEffect(footerHeight, screenHeight) {
                if (screenHeight > 0 && disclosureFooterScrolls(footerHeight, screenHeight)) footerScrolls = true
            }
        }
    }
}

@Composable
private fun Footer(copy: DisclosureCopy, onAgree: () -> Unit, onNotNow: () -> Unit, modifier: Modifier = Modifier) {
    Column(modifier = modifier, verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.md)) {
        Paragraph(copy.whoAgrees, MaterialTheme.typography.bodyLarge, OsraTheme.LocalOsraPalette.current.ink)
        Choices(copy, onAgree, onNotNow)
    }
}

@Composable
private fun Paragraph(text: String, style: TextStyle, color: Color, modifier: Modifier = Modifier) {
    Text(
        text = text,
        style = style.copy(textDirection = TextDirection.Unspecified),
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
