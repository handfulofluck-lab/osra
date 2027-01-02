package com.familyshield.agent.ui.parent

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.dp
import com.familyshield.agent.R
import com.familyshield.agent.ui.theme.OsraTheme
import com.familyshield.agent.ui.theme.OsraTokens

enum class ParentSettingsTone { OK, WARN, ALERT, NOTE }

/** One line about the phone's state. The button is there only when the parent can repair something. */
data class ParentSettingsLine(
    val text: String,
    val tone: ParentSettingsTone,
    val actionLabel: String? = null,
    val onAction: () -> Unit = {},
)

/** A page behind the parent settings page. */
data class ParentSettingsRow(val title: String, val onClick: () -> Unit)

data class ParentSettingsCopy(
    val title: String,
    val pairedLine: String,
    val lines: List<ParentSettingsLine>,
    /** Set while something is missing: then it is the page's main button. */
    val finishProtection: ParentSettingsRow?,
    val rows: List<ParentSettingsRow>,
    val repair: ParentSettingsRow,
    val repairing: Boolean,
    val repairError: String?,
    val removeProtection: ParentSettingsRow,
    val versionLine: String,
)

/** What a parent finds after the PIN. It names no id and no address: a family can't use them. */
@Composable
fun ParentSettingsScreen(copy: ParentSettingsCopy) {
    val palette = OsraTheme.LocalOsraPalette.current
    val spaces = OsraTokens.spaces
    val controlShape = RoundedCornerShape(OsraTheme.LocalOsraRadii.current.control)
    ParentPage {
        Column(verticalArrangement = Arrangement.spacedBy(spaces.xs)) {
            Text(
                text = copy.title,
                modifier = Modifier.semantics { heading() },
                style = MaterialTheme.typography.headlineSmall.anyDirection(),
                color = palette.ink,
            )
            Text(text = copy.pairedLine, style = MaterialTheme.typography.bodyMedium.anyDirection(), color = palette.muted)
        }
        ParentCard {
            copy.lines.forEachIndexed { index, line ->
                if (index > 0) HorizontalDivider(color = palette.line)
                StateLine(line, controlShape)
            }
        }
        copy.finishProtection?.let { finish ->
            Button(
                onClick = finish.onClick,
                modifier = Modifier.fillMaxWidth().heightIn(min = OsraTokens.sizes.primaryButtonHeight),
                shape = controlShape,
                colors = ButtonDefaults.buttonColors(containerColor = palette.primary, contentColor = palette.onPrimary),
            ) {
                ButtonText(finish.title)
            }
        }
        ParentCard {
            copy.rows.forEach { row ->
                PageRow(row, palette.ink)
                HorizontalDivider(color = palette.line)
            }
            PageRow(copy.repair, palette.ink, enabled = !copy.repairing)
            if (copy.repairError != null) {
                Text(
                    text = copy.repairError,
                    modifier = Modifier
                        .padding(start = spaces.lg, end = spaces.lg, bottom = spaces.md)
                        .semantics { liveRegion = LiveRegionMode.Polite },
                    style = MaterialTheme.typography.bodyMedium.anyDirection(),
                    color = palette.danger,
                )
            }
        }
        ParentCard { PageRow(copy.removeProtection, palette.danger) }
        Text(
            text = copy.versionLine,
            modifier = Modifier.fillMaxWidth(),
            style = MaterialTheme.typography.bodySmall.anyDirection(),
            color = palette.muted,
            textAlign = TextAlign.Center,
        )
    }
}

data class ProtectionOffCopy(
    val title: String,
    val body: String,
    val uninstallLabel: String,
    val turnOnLabel: String,
)

/** The end of "Remove protection": says that it worked, and what a parent can do now. */
@Composable
fun ProtectionOffScreen(copy: ProtectionOffCopy, onUninstall: () -> Unit, onTurnOn: () -> Unit) {
    val palette = OsraTheme.LocalOsraPalette.current
    val controlShape = RoundedCornerShape(OsraTheme.LocalOsraRadii.current.control)
    ParentPage {
        Text(
            text = copy.title,
            modifier = Modifier.semantics { heading() },
            style = MaterialTheme.typography.headlineSmall.anyDirection(),
            color = palette.ink,
        )
        Text(text = copy.body, style = MaterialTheme.typography.bodyLarge.anyDirection(), color = palette.ink)
        Button(
            onClick = onUninstall,
            modifier = Modifier.fillMaxWidth().heightIn(min = OsraTokens.sizes.primaryButtonHeight),
            shape = controlShape,
            colors = ButtonDefaults.buttonColors(containerColor = palette.primary, contentColor = palette.onPrimary),
        ) {
            ButtonText(copy.uninstallLabel)
        }
        OutlinedButton(
            onClick = onTurnOn,
            modifier = Modifier.fillMaxWidth().heightIn(min = OsraTokens.sizes.primaryButtonHeight),
            shape = controlShape,
            border = BorderStroke(1.dp, palette.border),
            colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.primary),
        ) {
            ButtonText(copy.turnOnLabel)
        }
    }
}

@Composable
private fun ParentPage(content: @Composable ColumnScope.() -> Unit) {
    val palette = OsraTheme.LocalOsraPalette.current
    val spaces = OsraTokens.spaces
    Surface(modifier = Modifier.fillMaxSize(), color = palette.page, contentColor = palette.ink) {
        Column(
            modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(spaces.lg),
            verticalArrangement = Arrangement.spacedBy(spaces.lg),
            content = content,
        )
    }
}

@Composable
private fun ParentCard(content: @Composable ColumnScope.() -> Unit) {
    val palette = OsraTheme.LocalOsraPalette.current
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(OsraTheme.LocalOsraRadii.current.card),
        color = palette.card,
        border = if (palette.cardBorder == OsraTheme.Transparent) null else BorderStroke(1.dp, palette.cardBorder),
    ) {
        Column(modifier = Modifier.fillMaxWidth(), content = content)
    }
}

@Composable
private fun StateLine(line: ParentSettingsLine, controlShape: RoundedCornerShape) {
    val palette = OsraTheme.LocalOsraPalette.current
    val spaces = OsraTokens.spaces
    Column(
        modifier = Modifier.fillMaxWidth().padding(horizontal = spaces.lg, vertical = spaces.md),
        verticalArrangement = Arrangement.spacedBy(spaces.sm),
    ) {
        Text(
            text = line.text,
            style = MaterialTheme.typography.bodyMedium.anyDirection(),
            color = when (line.tone) {
                ParentSettingsTone.OK -> palette.ok
                ParentSettingsTone.WARN -> palette.warn
                ParentSettingsTone.ALERT -> palette.danger
                ParentSettingsTone.NOTE -> palette.muted
            },
        )
        if (line.actionLabel != null) {
            OutlinedButton(
                onClick = line.onAction,
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                shape = controlShape,
                border = BorderStroke(1.dp, palette.border),
                colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.primary),
            ) {
                ButtonText(line.actionLabel)
            }
        }
    }
}

@Composable
private fun PageRow(row: ParentSettingsRow, color: Color, enabled: Boolean = true) {
    val palette = OsraTheme.LocalOsraPalette.current
    val spaces = OsraTokens.spaces
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(enabled = enabled, role = Role.Button, onClick = row.onClick)
            .heightIn(min = 56.dp)
            .padding(horizontal = spaces.lg, vertical = spaces.md),
        horizontalArrangement = Arrangement.spacedBy(spaces.md),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = row.title,
            modifier = Modifier.weight(1f),
            style = MaterialTheme.typography.bodyLarge.anyDirection(),
            color = if (enabled) color else palette.muted,
        )
        Icon(
            painter = painterResource(R.drawable.ic_kids_chevron_24),
            contentDescription = null,
            modifier = Modifier.size(20.dp),
            tint = palette.muted,
        )
    }
}

@Composable
private fun ButtonText(text: String) {
    Text(text = text, style = MaterialTheme.typography.labelLarge.anyDirection(), textAlign = TextAlign.Center)
}

private fun TextStyle.anyDirection(): TextStyle = copy(textDirection = TextDirection.Unspecified)
