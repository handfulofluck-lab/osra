package com.familyshield.agent.ui.pairing

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.dp
import com.familyshield.agent.R
import com.familyshield.agent.setup.OnboardingPolicy
import com.familyshield.agent.security.Digits
import com.familyshield.agent.ui.theme.OsraTheme
import com.familyshield.agent.ui.theme.OsraTokens

/**
 * The four stages of setting up a child's phone, numbered as in the Parent app. Its first two happen on the
 * parent's phone, so this app shows only the last two.
 */
enum class SetupStage(val number: Int, val nameRes: Int) {
    CHILD_PHONE(3, R.string.setup_stage_child_phone),
    FINISH(4, R.string.setup_stage_finish),
    ;

    companion object {
        const val TOTAL = 4
    }
}

/** Four bars and one line of words, so the stage is never told by colour alone. */
@Composable
internal fun SetupStageLine(stage: SetupStage, modifier: Modifier = Modifier) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.xs),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(OsraTokens.spaces.xs),
        ) {
            for (number in 1..SetupStage.TOTAL) {
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .height(5.dp)
                        .clip(RoundedCornerShape(radii.bar))
                        .background(if (number <= stage.number) palette.primary else palette.border),
                )
            }
        }
        Text(
            text = stringResource(
                R.string.setup_stage_line,
                OnboardingPolicy.formatWesternInt(stage.number),
                OnboardingPolicy.formatWesternInt(SetupStage.TOTAL),
                stringResource(stage.nameRes),
            ),
            style = MaterialTheme.typography.bodySmall.copy(textDirection = TextDirection.Unspecified),
            color = palette.muted,
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

/** What the next Settings page looks like: this app's row, with its switch on. */
@Composable
internal fun NextPageSwitchPicture(caption: String, appName: String) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.xs),
    ) {
        Text(
            text = caption,
            style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
            color = palette.ink,
        )
        // The caption says it all; without this, a screen reader would offer a switch that is only a drawing.
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clearAndSetSemantics { }
                .clip(RoundedCornerShape(radii.control))
                .background(palette.tint)
                .border(1.dp, palette.border, RoundedCornerShape(radii.control))
                .padding(OsraTokens.spaces.md),
            horizontalArrangement = Arrangement.spacedBy(OsraTokens.spaces.md),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = appName,
                style = MaterialTheme.typography.bodyLarge.copy(textDirection = TextDirection.Unspecified),
                color = palette.ink,
                modifier = Modifier.weight(1f),
            )
            Box(
                modifier = Modifier
                    .width(44.dp)
                    .height(24.dp)
                    .clip(CircleShape)
                    .background(palette.primary)
                    .padding(3.dp),
                contentAlignment = Alignment.CenterEnd,
            ) {
                Box(modifier = Modifier.size(18.dp).clip(CircleShape).background(palette.switchKnob))
            }
        }
    }
}

data class SetupPinCopy(
    val brandLabel: String,
    val title: String,
    val body: String,
    val pinLabel: String,
    val repeatLabel: String,
    val hint: String,
    val saveButton: String,
)

/**
 * ADR-0010 step 1. [onSave] gets both entries as typed and returns the reason they were refused, or null when
 * the PIN was saved and the next page is already showing.
 */
@Composable
fun SetupPinScreen(
    copy: SetupPinCopy,
    maxLength: Int,
    onSave: (pin: String, repeated: String) -> String?,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    // Not rememberSaveable: a PIN must not be written into the saved state of the activity.
    var pin by remember { mutableStateOf("") }
    var repeated by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    val save = { error = onSave(pin, repeated) }

    SetupFinishPage(
        brandLabel = copy.brandLabel,
        title = copy.title,
        body = copy.body,
        content = {
            PinField(
                label = copy.pinLabel,
                hint = copy.hint,
                value = pin,
                onValueChange = { pin = Digits.only(it, maxLength); error = null },
                refused = error != null,
                imeAction = ImeAction.Next,
            )
            PinField(
                label = copy.repeatLabel,
                hint = copy.hint,
                value = repeated,
                onValueChange = { repeated = Digits.only(it, maxLength); error = null },
                refused = error != null,
                imeAction = ImeAction.Done,
                onDone = save,
            )
            error?.let { reason ->
                Text(
                    text = reason,
                    style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
                    color = palette.danger,
                    modifier = Modifier
                        .fillMaxWidth()
                        .semantics { liveRegion = LiveRegionMode.Polite },
                )
            }
        },
        actions = { SetupPrimaryButton(text = copy.saveButton, onClick = save) },
    )
}

/** Device admin, and the page for a phone whose Knox list still holds OSRA. */
data class SetupProtectCopy(
    val brandLabel: String,
    val title: String,
    val paragraphs: List<String>,
    val primaryButton: String,
    val secondaryButtons: List<String> = emptyList(),
    val isProblem: Boolean = false,
)

@Composable
fun SetupProtectScreen(
    copy: SetupProtectCopy,
    onPrimary: () -> Unit,
    onSecondary: (index: Int) -> Unit = {},
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    SetupFinishPage(
        brandLabel = copy.brandLabel,
        title = copy.title,
        titleIsProblem = copy.isProblem,
        body = copy.paragraphs.first(),
        content = {
            copy.paragraphs.drop(1).forEach { paragraph ->
                Text(
                    text = paragraph,
                    style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
                    color = palette.ink,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        },
        actions = {
            SetupPrimaryButton(text = copy.primaryButton, onClick = onPrimary)
            copy.secondaryButtons.forEachIndexed { index, label ->
                OutlinedButton(
                    onClick = { onSecondary(index) },
                    modifier = Modifier
                        .fillMaxWidth()
                        .defaultMinSize(minHeight = OsraTokens.sizes.primaryButtonHeight),
                    shape = RoundedCornerShape(radii.control),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.primary),
                ) {
                    Text(
                        text = label,
                        style = MaterialTheme.typography.labelLarge.copy(textDirection = TextDirection.Unspecified),
                        textAlign = TextAlign.Center,
                    )
                }
            }
        },
    )
}

/**
 * The frame of the last stage. The buttons sit at the bottom while everything fits, and scroll with the page when
 * large text or the keyboard leaves no room, so they can always be reached.
 */
@Composable
private fun SetupFinishPage(
    brandLabel: String,
    title: String,
    body: String,
    titleIsProblem: Boolean = false,
    content: @Composable ColumnScope.() -> Unit,
    actions: @Composable ColumnScope.() -> Unit,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.page)
            .systemBarsPadding(),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .heightIn(min = maxHeight)
                .padding(horizontal = OsraTokens.spaces.lg, vertical = OsraTokens.spaces.md),
            verticalArrangement = Arrangement.SpaceBetween,
        ) {
            Column(
                modifier = Modifier.fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.md),
            ) {
                SetupStageLine(stage = SetupStage.FINISH)
                OsraBrandMark(brandLabel = brandLabel, compact = true)
                Surface(
                    modifier = Modifier
                        .fillMaxWidth()
                        .border(1.dp, palette.cardBorder, RoundedCornerShape(radii.card)),
                    color = palette.card,
                    shape = RoundedCornerShape(radii.card),
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(OsraTokens.spaces.md),
                        verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.md),
                    ) {
                        SetupTitle(
                            text = title,
                            style = MaterialTheme.typography.titleLarge.copy(textDirection = TextDirection.Unspecified),
                            color = if (titleIsProblem) palette.danger else palette.ink,
                            modifier = Modifier.semantics { heading() },
                        )
                        Text(
                            text = body,
                            style = MaterialTheme.typography.bodyLarge.copy(textDirection = TextDirection.Unspecified),
                            color = palette.muted,
                        )
                        content()
                    }
                }
            }
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = OsraTokens.spaces.lg),
                verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.sm),
                content = actions,
            )
        }
    }
}

@Composable
private fun SetupPrimaryButton(text: String, onClick: () -> Unit) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    Button(
        onClick = onClick,
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = OsraTokens.sizes.primaryButtonHeight),
        shape = RoundedCornerShape(radii.control),
        colors = ButtonDefaults.buttonColors(
            containerColor = palette.primary,
            contentColor = palette.onPrimary,
        ),
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.labelLarge.copy(textDirection = TextDirection.Unspecified),
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
private fun PinField(
    label: String,
    hint: String,
    value: String,
    onValueChange: (String) -> Unit,
    refused: Boolean,
    imeAction: ImeAction,
    onDone: () -> Unit = {},
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.xs),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelLarge.copy(textDirection = TextDirection.Unspecified),
            color = palette.ink,
            // The field below carries the same words for a screen reader.
            modifier = Modifier.clearAndSetSemantics { },
        )
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = true,
            textStyle = MaterialTheme.typography.titleLarge.copy(
                color = palette.ink,
                textDirection = TextDirection.Ltr,
            ),
            cursorBrush = SolidColor(palette.primary),
            visualTransformation = PasswordVisualTransformation(),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword, imeAction = imeAction),
            keyboardActions = KeyboardActions(onDone = { onDone() }),
            modifier = Modifier
                .fillMaxWidth()
                .semantics { contentDescription = label }
                .defaultMinSize(minHeight = OsraTokens.sizes.primaryButtonHeight)
                .clip(RoundedCornerShape(radii.control))
                .background(palette.page)
                .border(
                    width = 1.5.dp,
                    color = if (refused) palette.danger else palette.border,
                    shape = RoundedCornerShape(radii.control),
                )
                .padding(horizontal = OsraTokens.spaces.md, vertical = OsraTokens.spaces.sm),
            decorationBox = { innerTextField ->
                Box(contentAlignment = Alignment.CenterStart) {
                    if (value.isEmpty()) {
                        Text(
                            text = hint,
                            style = MaterialTheme.typography.bodyLarge.copy(textDirection = TextDirection.Unspecified),
                            color = palette.muted,
                        )
                    }
                    innerTextField()
                }
            },
        )
    }
}
