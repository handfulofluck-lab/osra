package com.familyshield.agent.ui.pairing

import android.content.Context
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.familyshield.agent.R
import com.familyshield.agent.ui.theme.OsraTheme
import com.familyshield.agent.ui.theme.OsraTokens

/**
 * C-05 (#1179): Single disclosure row inside the "What OSRA checks" transparency card.
 */
data class TransparencyItemCopy(
    val title: String,
    val subtitle: String,
)

/**
 * C-05 (#1179): "What OSRA checks" + "Never hidden" transparency card shown on welcome and the
 * final family agreement screen.
 */
data class TransparencyCardCopy(
    val title: String,
    val badge: String,
    val items: List<TransparencyItemCopy>,
)

/**
 * C-05 (#1179): Compact upcoming-steps roadmap shown on the welcome screen.
 */
data class RoadmapCardCopy(
    val heading: String,
    val lines: List<String>,
)

/**
 * Words passed into [OnboardingWelcomeScreen] from Android resources (`setup_welcome_*`, `c05_*`),
 * so the composable holds no hardcoded strings and renders EN/AR identically.
 */
data class WelcomeCopy(
    val brandLabel: String,
    val title: String,
    val body: String,
    val start: String,
    val stepBadge: String? = null,
    val transparencyCard: TransparencyCardCopy? = null,
    val roadmapCard: RoadmapCardCopy? = null,
    val footerHint: String? = null,
)

/**
 * C-05 (#1208 B2): One real family rule row shown on the agreement screen (daily limit, bedtime,
 * school hours, or blocked categories).
 */
data class FamilyRuleItemCopy(
    val label: String,
    val value: String,
)

/**
 * C-05 (#1208 B2): Real family rules summary card shown on the agreement screen. Null or empty
 * hides the section instead of repeating the welcome transparency card.
 */
data class FamilyRulesCardCopy(
    val items: List<FamilyRuleItemCopy>,
)

/**
 * C-05 (#1208 B1): QR review state rendered inside [OnboardingPairingStepScreen] so Roadmap 3.2's
 * scan -> review -> explicit confirm gate stays intact on the C-05 pairing step.
 */
data class ScannedPairingReviewCopy(
    val title: String,
    val codeLine: String,
    val checkLine: String,
    val confirmButton: String,
    val cancelButton: String,
)

/**
 * C-05 (#1208 B1, #1452): Words passed into [OnboardingPairingStepScreen] from Android resources.
 * When a server URL is preset or scanned, [serverLabel] and [serverGuidance] stay null so the field
 * remains hidden. On a debug build with no server preset/scanned, [serverLabel] + [serverHint]
 * render an editable Server URL field; on a non-debug build with no server preset/scanned,
 * [serverGuidance] directs the user to scan the parent's QR code.
 */
data class PairingStepCopy(
    val brandLabel: String,
    val stepBadge: String,
    val title: String,
    val codeLabel: String,
    val codeHint: String,
    val connectButton: String,
    val scanQrButton: String,
    val wipeNotice: String? = null,
    /** Title and text after the phone was removed from its family; the way to pair stays below it. */
    val removedNotice: Pair<String, String>? = null,
    val scannedReview: ScannedPairingReviewCopy? = null,
    val serverLabel: String? = null,
    val serverHint: String? = null,
    val serverGuidance: String? = null,
)

/**
 * C-05 (#1179, Pick 0 — agreement last): Final family rules agreement card rendered after pairing
 * and required permissions are complete, right before opening the child home screen.
 */
data class FamilyAgreementCopy(
    val brandLabel: String,
    val stepBadge: String,
    val title: String,
    val body: String,
    val progressLine: String,
    val rulesCard: FamilyRulesCardCopy? = null,
    val captureNotice: String? = null,
    val optionalCallSmsPrompt: String? = null,
    val optionalCallSmsButton: String? = null,
    /** #1287 finding 5: the named done state ("✓ Calls and texts: on") once both grants are held. */
    val optionalCallSmsDone: String? = null,
    val finishButton: String,
)

/**
 * Issue #1131: Android 13+ non-store install guidance shown on the Accessibility step until the
 * service is actually bound.
 */
data class RestrictedSettingsGuideCopy(
    val steps: List<String>,
    val openAppInfoButton: String,
    val waitingLine: String,
)

/**
 * Words passed into [OnboardingPermissionStepScreen] from Android resources
 * (`OnboardingPolicy.Grant.*`, `setup_grant_button`, etc.).
 */
data class PermissionStepCopy(
    val brandLabel: String,
    val progressLine: String,
    val title: String,
    val whyOneSentence: String,
    val grantButton: String,
    val optionalBadge: String? = null,
    /** ADR-0098: the way through the list that the button opens. */
    val listHint: String? = null,
    val oemHint: String? = null,
    val restrictedSettingsGuide: RestrictedSettingsGuideCopy? = null,
    val confirmHint: String? = null,
    val confirmButton: String? = null,
    /** #1423: after returning from MIUI battery settings, promote confirm to primary and demote reopen. */
    val confirmAsPrimary: Boolean = false,
    /** #1287 finding 3: the OS still reads the MIUI switch as off after the parent turned it on. */
    val stillOffWarning: String? = null,
    val skipLabel: String? = null,
    val checklistLabel: String? = null,
)

/**
 * U44 (#952): Branded first-launch welcome screen built on [OsraTheme] (`LocalOsraPalette`,
 * `LocalOsraRadii`, ADR-0038 page/primary tokens) with the OSRA mark, two-line max title,
 * concise body, and a 52 dp minHeight Start button.
 */
@Composable
fun OnboardingWelcomeScreen(
    copy: WelcomeCopy,
    onStart: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val scroll = rememberScrollState()

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(palette.page)
            .systemBarsPadding()
            .verticalScroll(scroll)
            .padding(horizontal = OsraTokens.spaces.xl, vertical = OsraTokens.spaces.lg),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.SpaceBetween,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(top = OsraTokens.spaces.md),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            OsraBrandMark(brandLabel = copy.brandLabel, compact = copy.transparencyCard != null)
            copy.stepBadge?.let { badge ->
                Spacer(modifier = Modifier.height(OsraTokens.spaces.sm))
                Box(
                    modifier = Modifier
                        .clip(RoundedCornerShape(radii.bar))
                        .background(palette.tint)
                        .padding(horizontal = OsraTokens.spaces.md, vertical = OsraTokens.spaces.xs),
                ) {
                    Text(
                        text = badge,
                        style = MaterialTheme.typography.labelMedium.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.primary,
                    )
                }
            }
            Spacer(modifier = Modifier.height(OsraTokens.spaces.md))
            Text(
                text = copy.title,
                style = MaterialTheme.typography.headlineMedium.copy(
                    textDirection = TextDirection.Unspecified,
                ),
                color = palette.ink,
                textAlign = TextAlign.Center,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.fillMaxWidth(),
            )
            Spacer(modifier = Modifier.height(OsraTokens.spaces.sm))
            Text(
                text = copy.body,
                style = MaterialTheme.typography.bodyLarge.copy(
                    textDirection = TextDirection.Unspecified,
                ),
                color = palette.muted,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
            copy.transparencyCard?.let { card ->
                Spacer(modifier = Modifier.height(OsraTokens.spaces.lg))
                OsraTransparencyCard(card = card)
            }
            copy.roadmapCard?.let { roadmap ->
                Spacer(modifier = Modifier.height(OsraTokens.spaces.md))
                Surface(
                    modifier = Modifier
                        .fillMaxWidth()
                        .border(
                            width = 1.dp,
                            color = palette.cardBorder,
                            shape = RoundedCornerShape(radii.card),
                        ),
                    color = palette.card,
                    shape = RoundedCornerShape(radii.card),
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(OsraTokens.spaces.md),
                        verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.xs),
                    ) {
                        Text(
                            text = roadmap.heading,
                            style = MaterialTheme.typography.labelMedium.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.muted,
                            fontWeight = FontWeight.SemiBold,
                        )
                        roadmap.lines.forEach { line ->
                            Text(
                                text = line,
                                style = MaterialTheme.typography.bodyMedium.copy(
                                    textDirection = TextDirection.Unspecified,
                                ),
                                color = palette.ink,
                            )
                        }
                    }
                }
            }
        }

        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(top = OsraTokens.spaces.lg),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.sm),
        ) {
            copy.footerHint?.let { hint ->
                Text(
                    text = hint,
                    style = MaterialTheme.typography.bodySmall.copy(
                        textDirection = TextDirection.Unspecified,
                    ),
                    color = palette.muted,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            Button(
                onClick = onStart,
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
                    text = copy.start,
                    style = MaterialTheme.typography.labelLarge.copy(
                        textDirection = TextDirection.Unspecified,
                    ),
                    maxLines = 2,
                    textAlign = TextAlign.Center,
                )
            }
        }
    }
}

/**
 * U90 (#650): at large text (>= 1.5x, e.g. 200% on 320 dp), pin only the primary grant button
 * and scroll secondary actions (confirm hint/button, skip, checklist) with the step content
 * so the step title and explanation stay visible above the fold.
 */
internal const val LARGE_TEXT_FONT_SCALE_THRESHOLD = 1.5f

internal fun shouldScrollSecondaryActions(fontScale: Float): Boolean =
    fontScale >= LARGE_TEXT_FONT_SCALE_THRESHOLD

internal enum class PermissionStepActionSlot {
    PRIMARY_GRANT,
    CONFIRM_HINT,
    CONFIRM_BUTTON,
    SKIP_BUTTON,
    CHECKLIST_BUTTON,
}

internal data class PermissionStepActionPlacement(
    val scrollable: List<PermissionStepActionSlot>,
    val pinned: List<PermissionStepActionSlot>,
)

/**
 * Single source of truth for which action slots scroll with the permission step card vs stay
 * pinned at the bottom of [OnboardingPermissionStepScreen].
 */
internal fun permissionStepActionPlacement(
    fontScale: Float,
    hasConfirmHint: Boolean,
    hasConfirmButton: Boolean,
    hasSkipButton: Boolean,
    hasChecklistButton: Boolean,
    confirmAsPrimary: Boolean = false,
): PermissionStepActionPlacement {
    val promoteConfirm = confirmAsPrimary && hasConfirmButton
    val secondary = buildList {
        if (promoteConfirm) {
            add(PermissionStepActionSlot.PRIMARY_GRANT)
        } else if (hasConfirmButton) {
            if (hasConfirmHint) add(PermissionStepActionSlot.CONFIRM_HINT)
            add(PermissionStepActionSlot.CONFIRM_BUTTON)
        }
        if (hasSkipButton) add(PermissionStepActionSlot.SKIP_BUTTON)
        if (hasChecklistButton) add(PermissionStepActionSlot.CHECKLIST_BUTTON)
    }
    // #1568 (UI/UX Bureau 7452154355): a promoted Confirm pins only its button. Its multi-line hint
    // scrolls with the step body under the OEM chip, so at 320dp / 2.0x the pinned footer no longer
    // eats most of the screen (same pattern as the overlay step).
    val scrollLead = if (promoteConfirm && hasConfirmHint) {
        listOf(PermissionStepActionSlot.CONFIRM_HINT)
    } else {
        emptyList()
    }
    val pinnedLead = buildList {
        if (promoteConfirm) {
            add(PermissionStepActionSlot.CONFIRM_BUTTON)
        } else {
            add(PermissionStepActionSlot.PRIMARY_GRANT)
        }
    }
    return if (shouldScrollSecondaryActions(fontScale)) {
        PermissionStepActionPlacement(
            scrollable = scrollLead + secondary,
            pinned = pinnedLead,
        )
    } else {
        PermissionStepActionPlacement(
            scrollable = scrollLead,
            pinned = pinnedLead + secondary,
        )
    }
}

/**
 * U44 (#952): Single-permission setup step screen on [OsraTheme] tokens, presenting the OSRA mark,
 * permission title, one-sentence explanation, optional OEM guidance, and primary 52 dp action.
 */
@Composable
fun OnboardingPermissionStepScreen(
    copy: PermissionStepCopy,
    onGrant: () -> Unit,
    onOpenAppInfo: (() -> Unit)? = null,
    onConfirm: (() -> Unit)? = null,
    onSkip: (() -> Unit)? = null,
    onOpenChecklist: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val scroll = rememberScrollState()
    val hint = shownHint(copy.listHint, copy.oemHint)
    val hintFirst = copy.listHint != null && LocalDensity.current.fontScale >= ONE_HINT_FONT_SCALE
    val placement = permissionStepActionPlacement(
        fontScale = LocalDensity.current.fontScale,
        hasConfirmHint = copy.confirmHint != null,
        hasConfirmButton = onConfirm != null && copy.confirmButton != null,
        hasSkipButton = onSkip != null && copy.skipLabel != null,
        hasChecklistButton = onOpenChecklist != null && copy.checklistLabel != null,
        confirmAsPrimary = copy.confirmAsPrimary,
    )

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(palette.page)
            .systemBarsPadding()
            .padding(horizontal = OsraTokens.spaces.lg, vertical = OsraTokens.spaces.md),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(scroll),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            OsraBrandMark(brandLabel = copy.brandLabel, compact = true)
            Spacer(modifier = Modifier.height(OsraTokens.spaces.sm))
            Text(
                text = copy.progressLine,
                style = MaterialTheme.typography.bodySmall.copy(
                    textDirection = TextDirection.Unspecified,
                ),
                color = palette.primary,
                fontWeight = FontWeight.Medium,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
            Spacer(modifier = Modifier.height(OsraTokens.spaces.md))

            Surface(
                modifier = Modifier
                    .fillMaxWidth()
                    .border(
                        width = 1.dp,
                        color = palette.cardBorder,
                        shape = RoundedCornerShape(radii.card),
                    ),
                color = palette.card,
                shape = RoundedCornerShape(radii.card),
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(OsraTokens.spaces.md),
                    verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.sm),
                ) {
                    copy.optionalBadge?.let { badge ->
                        Box(
                            modifier = Modifier
                                .clip(RoundedCornerShape(radii.bar))
                                .background(palette.tint)
                                .padding(horizontal = OsraTokens.spaces.md, vertical = OsraTokens.spaces.xs),
                        ) {
                            Text(
                                text = badge,
                                style = MaterialTheme.typography.labelMedium.copy(
                                    textDirection = TextDirection.Unspecified,
                                ),
                                color = palette.primary,
                            )
                        }
                    }

                    Text(
                        text = copy.title,
                        style = MaterialTheme.typography.titleLarge.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.ink,
                    )

                    // At large text the reason alone fills a small screen, and the way through the list must not be missed.
                    if (hintFirst) StepHint(hint)

                    Text(
                        text = copy.whyOneSentence,
                        style = MaterialTheme.typography.bodyLarge.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.muted,
                    )

                    copy.restrictedSettingsGuide?.let { guide ->
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(radii.control))
                                .background(palette.tint)
                                .border(1.dp, palette.border, RoundedCornerShape(radii.control))
                                .padding(OsraTokens.spaces.md),
                            verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.xs),
                        ) {
                            guide.steps.forEachIndexed { index, stepText ->
                                Text(
                                    text = "${index + 1}. $stepText",
                                    style = MaterialTheme.typography.bodySmall.copy(
                                        textDirection = TextDirection.Unspecified,
                                    ),
                                    color = palette.ink,
                                )
                                // U74 fix 1: place "Open app info" straight after step 1 so the parent
                                // can jump to App info right after tapping OK on "Restricted setting".
                                if (index == 0 && onOpenAppInfo != null) {
                                    Spacer(modifier = Modifier.height(OsraTokens.spaces.xs))
                                    OutlinedButton(
                                        onClick = onOpenAppInfo,
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .defaultMinSize(minHeight = OsraTokens.sizes.primaryButtonHeight),
                                        shape = RoundedCornerShape(radii.control),
                                    ) {
                                        Text(
                                            text = guide.openAppInfoButton,
                                            style = MaterialTheme.typography.labelLarge.copy(
                                                textDirection = TextDirection.Unspecified,
                                            ),
                                            textAlign = TextAlign.Center,
                                        )
                                    }
                                    Spacer(modifier = Modifier.height(OsraTokens.spaces.xs))
                                }
                            }
                            Text(
                                text = guide.waitingLine,
                                style = MaterialTheme.typography.bodySmall.copy(
                                    textDirection = TextDirection.Unspecified,
                                ),
                                color = palette.muted,
                            )
                        }
                    }

                    if (!hintFirst) StepHint(hint)
                }
            }

            if (placement.scrollable.isNotEmpty()) {
                Spacer(modifier = Modifier.height(OsraTokens.spaces.md))
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.xs),
                ) {
                    placement.scrollable.forEach { slot ->
                        RenderPermissionStepActionSlot(
                            slot = slot,
                            copy = copy,
                            onGrant = onGrant,
                            onConfirm = onConfirm,
                            onSkip = onSkip,
                            onOpenChecklist = onOpenChecklist,
                        )
                    }
                }
            }
        }

        Spacer(modifier = Modifier.height(if (placement.scrollable.isNotEmpty()) OsraTokens.spaces.sm else OsraTokens.spaces.md))

        Column(
            modifier = Modifier.fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.xs),
        ) {
            placement.pinned.forEach { slot ->
                RenderPermissionStepActionSlot(
                    slot = slot,
                    copy = copy,
                    onGrant = onGrant,
                    onConfirm = onConfirm,
                    onSkip = onSkip,
                    onOpenChecklist = onOpenChecklist,
                )
            }
        }

        // #1287 finding 3: the step stays open and says why, under the action the parent just took.
        copy.stillOffWarning?.let { warning ->
            Text(
                text = warning,
                style = MaterialTheme.typography.bodySmall.copy(
                    textDirection = TextDirection.Unspecified,
                ),
                color = palette.warn,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

@Composable
private fun RenderPermissionStepActionSlot(
    slot: PermissionStepActionSlot,
    copy: PermissionStepCopy,
    onGrant: () -> Unit,
    onConfirm: (() -> Unit)?,
    onSkip: (() -> Unit)?,
    onOpenChecklist: (() -> Unit)?,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val promoteConfirm = copy.confirmAsPrimary && onConfirm != null && copy.confirmButton != null
    when (slot) {
        PermissionStepActionSlot.PRIMARY_GRANT -> {
            if (promoteConfirm) {
                OutlinedButton(
                    onClick = onGrant,
                    modifier = Modifier
                        .fillMaxWidth()
                        .defaultMinSize(minHeight = OsraTokens.sizes.primaryButtonHeight),
                    shape = RoundedCornerShape(radii.control),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.primary),
                ) {
                    Text(
                        text = copy.grantButton,
                        style = MaterialTheme.typography.labelLarge.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        textAlign = TextAlign.Center,
                    )
                }
            } else {
                Button(
                    onClick = onGrant,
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
                        text = copy.grantButton,
                        style = MaterialTheme.typography.labelLarge.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        textAlign = TextAlign.Center,
                    )
                }
            }
        }

        PermissionStepActionSlot.CONFIRM_HINT -> {
            copy.confirmHint?.let { hint ->
                Text(
                    text = hint,
                    style = MaterialTheme.typography.bodySmall.copy(
                        textDirection = TextDirection.Unspecified,
                    ),
                    color = palette.muted,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }

        PermissionStepActionSlot.CONFIRM_BUTTON -> {
            if (onConfirm != null && copy.confirmButton != null) {
                if (promoteConfirm) {
                    Button(
                        onClick = onConfirm,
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
                            text = copy.confirmButton,
                            style = MaterialTheme.typography.labelLarge.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            textAlign = TextAlign.Center,
                        )
                    }
                } else {
                    OutlinedButton(
                        onClick = onConfirm,
                        modifier = Modifier
                            .fillMaxWidth()
                            .defaultMinSize(minHeight = OsraTokens.sizes.primaryButtonHeight),
                        shape = RoundedCornerShape(radii.control),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.primary),
                    ) {
                        Text(
                            text = copy.confirmButton,
                            style = MaterialTheme.typography.labelLarge.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            textAlign = TextAlign.Center,
                        )
                    }
                }
            }
        }

        PermissionStepActionSlot.SKIP_BUTTON -> {
            if (onSkip != null && copy.skipLabel != null) {
                OutlinedButton(
                    onClick = onSkip,
                    modifier = Modifier
                        .fillMaxWidth()
                        .defaultMinSize(minHeight = OsraTokens.sizes.primaryButtonHeight),
                    shape = RoundedCornerShape(radii.control),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.ink),
                ) {
                    Text(
                        text = copy.skipLabel,
                        style = MaterialTheme.typography.labelLarge.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        textAlign = TextAlign.Center,
                    )
                }
            }
        }

        PermissionStepActionSlot.CHECKLIST_BUTTON -> {
            if (onOpenChecklist != null && copy.checklistLabel != null) {
                TextButton(
                    onClick = onOpenChecklist,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text = copy.checklistLabel,
                        style = MaterialTheme.typography.labelLarge.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.primary,
                        textAlign = TextAlign.Center,
                    )
                }
            }
        }
    }
}

@Composable
private fun OsraBrandMark(brandLabel: String, compact: Boolean = false) {
    val palette = OsraTheme.LocalOsraPalette.current
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(if (compact) OsraTokens.spaces.xs else OsraTokens.spaces.sm),
    ) {
        Box(
            modifier = Modifier
                .size(if (compact) 48.dp else 64.dp)
                .clip(CircleShape)
                .background(palette.tint)
                .border(1.5.dp, palette.primary, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            Image(
                painter = painterResource(id = R.drawable.ic_app_foreground),
                contentDescription = brandLabel,
                modifier = Modifier.size(if (compact) 32.dp else 44.dp),
            )
        }
        Text(
            text = brandLabel,
            style = MaterialTheme.typography.labelLarge.copy(
                textDirection = TextDirection.Unspecified,
            ),
            color = palette.primary,
            fontWeight = FontWeight.Bold,
        )
    }
}

/** From this text size on, a page keeps only the way through the list; both hints together would be too long. */
internal const val ONE_HINT_FONT_SCALE = 1.5f

/** The way through the list comes first, the maker's hint below it. */
internal fun hintText(listHint: String?, oemHint: String?, fontScale: Float): String? =
    if (listHint != null && fontScale >= ONE_HINT_FONT_SCALE) listHint
    else listOfNotNull(listHint, oemHint).joinToString("\n\n").ifEmpty { null }

@Composable
private fun shownHint(listHint: String?, oemHint: String?): String? =
    hintText(listHint, oemHint, LocalDensity.current.fontScale)

@Composable
private fun StepHint(hint: String?) {
    if (hint == null) return
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(radii.control))
            .background(palette.tint)
            .border(1.dp, palette.border, RoundedCornerShape(radii.control))
            .padding(OsraTokens.spaces.md),
    ) {
        Text(
            text = hint,
            style = MaterialTheme.typography.bodySmall.copy(textDirection = TextDirection.Unspecified),
            color = palette.ink,
        )
    }
}

/** Row model for [OnboardingChecklistScreen], carrying resolved strings and live OS status. */
data class ChecklistRowUi(
    val title: String,
    val whyOneSentence: String,
    val granted: Boolean,
    val required: Boolean,
    val optionalBadge: String?,
    val oemHint: String?,
    val listHint: String? = null,
    val grantLabel: String,
    val onGrant: () -> Unit,
)

/** Resolved words and actions for [OnboardingChecklistScreen]. */
data class ChecklistCopy(
    val brandLabel: String,
    val title: String,
    val progressLine: String,
    val canComplete: Boolean,
    val intro: String?,
    val rows: List<ChecklistRowUi>,
    val footerLabel: String?,
    val onFooterClick: (() -> Unit)?,
)

/** Branded Compose loading state rendered before pairing/welcome route resolves. */
@Composable
fun OnboardingLoadingScreen(
    brandLabel: String,
    title: String,
    modifier: Modifier = Modifier,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    Column(
        modifier = modifier
            .fillMaxSize()
            .background(palette.page)
            .systemBarsPadding()
            .padding(OsraTokens.spaces.xl),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        OsraBrandMark(brandLabel = brandLabel)
        Spacer(modifier = Modifier.height(OsraTokens.spaces.lg))
        Text(
            text = title,
            style = MaterialTheme.typography.titleLarge.copy(textDirection = TextDirection.Unspecified),
            color = palette.ink,
            textAlign = TextAlign.Center,
        )
        Spacer(modifier = Modifier.height(OsraTokens.spaces.lg))
        CircularProgressIndicator(color = palette.primary)
    }
}

/**
 * U101: Pure presentation decision for a single row in [OnboardingChecklistScreen].
 * Granted rows render a compact Done pill in the badge slot and hide the reason/hint/button;
 * ungranted rows render the optional badge (if any), reason, OEM hint (if any), and grant button.
 */
internal data class ChecklistRowPresentation(
    val showDonePill: Boolean,
    val donePillLabel: String?,
    val optionalBadge: String?,
    val showReason: Boolean,
    val showOemHint: Boolean,
    val showGrantButton: Boolean,
)

internal fun checklistRowPresentation(
    row: ChecklistRowUi,
    doneLabel: String,
): ChecklistRowPresentation = if (row.granted) {
    ChecklistRowPresentation(
        showDonePill = true,
        donePillLabel = doneLabel,
        optionalBadge = null,
        showReason = false,
        showOemHint = false,
        showGrantButton = false,
    )
} else {
    ChecklistRowPresentation(
        showDonePill = false,
        donePillLabel = null,
        optionalBadge = row.optionalBadge,
        showReason = true,
        showOemHint = row.oemHint != null || row.listHint != null,
        showGrantButton = true,
    )
}

/**
 * U44 (#952): Branded checklist overview built on [OsraTheme] tokens (`LocalOsraPalette`,
 * `LocalOsraRadii`, `primaryButtonHeight`) — replaces the legacy bare system-colored list.
 */
@Composable
fun OnboardingChecklistScreen(
    copy: ChecklistCopy,
    modifier: Modifier = Modifier,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val doneLabel = stringResource(R.string.setup_done)
    val scroll = rememberScrollState()

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(palette.page)
            .systemBarsPadding()
            .verticalScroll(scroll)
            .padding(horizontal = OsraTokens.spaces.xl, vertical = OsraTokens.spaces.lg),
        verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.md),
    ) {
        Column(
            modifier = Modifier.fillMaxWidth(),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            OsraBrandMark(brandLabel = copy.brandLabel)
            Spacer(modifier = Modifier.height(OsraTokens.spaces.md))
            Text(
                text = copy.title,
                style = MaterialTheme.typography.headlineSmall.copy(textDirection = TextDirection.Unspecified),
                color = palette.ink,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
            Spacer(modifier = Modifier.height(OsraTokens.spaces.xs))
            Text(
                text = copy.progressLine,
                style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
                color = if (copy.canComplete) palette.ok else palette.danger,
                fontWeight = FontWeight.Medium,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
        }

        copy.intro?.let { intro ->
            Text(
                text = intro,
                style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
                color = palette.muted,
                modifier = Modifier.fillMaxWidth(),
            )
        }

        copy.rows.forEach { row ->
            val presentation = checklistRowPresentation(row, doneLabel)
            Surface(
                modifier = Modifier
                    .fillMaxWidth()
                    .border(
                        width = 1.dp,
                        color = palette.cardBorder,
                        shape = RoundedCornerShape(radii.card),
                    ),
                color = palette.card,
                shape = RoundedCornerShape(radii.card),
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(OsraTokens.spaces.md),
                    verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.sm),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            text = row.title,
                            style = MaterialTheme.typography.titleMedium.copy(textDirection = TextDirection.Unspecified),
                            color = when {
                                row.granted -> palette.ok
                                row.required -> palette.danger
                                else -> palette.ink
                            },
                            modifier = Modifier.weight(1f),
                        )
                        if (presentation.showDonePill && presentation.donePillLabel != null) {
                            Row(
                                modifier = Modifier
                                    .padding(start = OsraTokens.spaces.sm)
                                    .clip(RoundedCornerShape(radii.bar))
                                    .background(palette.tint)
                                    .padding(
                                        horizontal = OsraTokens.spaces.sm,
                                        vertical = OsraTokens.spaces.xxs,
                                    ),
                                horizontalArrangement = Arrangement.spacedBy(OsraTokens.spaces.xxs),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.Check,
                                    contentDescription = null,
                                    tint = palette.ok,
                                    modifier = Modifier.size(14.dp),
                                )
                                Text(
                                    text = presentation.donePillLabel,
                                    style = MaterialTheme.typography.labelSmall.copy(textDirection = TextDirection.Unspecified),
                                    color = palette.ok,
                                )
                            }
                        } else {
                            presentation.optionalBadge?.let { badge ->
                                Box(
                                    modifier = Modifier
                                        .padding(start = OsraTokens.spaces.sm)
                                        .clip(RoundedCornerShape(radii.bar))
                                        .background(palette.tint)
                                        .padding(horizontal = OsraTokens.spaces.sm, vertical = OsraTokens.spaces.xxs),
                                ) {
                                    Text(
                                        text = badge,
                                        style = MaterialTheme.typography.labelSmall.copy(textDirection = TextDirection.Unspecified),
                                        color = palette.primary,
                                    )
                                }
                            }
                        }
                    }

                    if (presentation.showReason) {
                        Text(
                            text = row.whyOneSentence,
                            style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
                            color = palette.muted,
                        )
                    }
                    if (presentation.showOemHint) {
                        shownHint(row.listHint, row.oemHint)?.let { hint ->
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(radii.control))
                                    .background(palette.tint)
                                    .border(1.dp, palette.border, RoundedCornerShape(radii.control))
                                    .padding(OsraTokens.spaces.sm),
                            ) {
                                Text(
                                    text = hint,
                                    style = MaterialTheme.typography.bodySmall.copy(textDirection = TextDirection.Unspecified),
                                    color = palette.ink,
                                )
                            }
                        }
                    }
                    if (presentation.showGrantButton) {
                        Button(
                            onClick = row.onGrant,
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
                                text = row.grantLabel,
                                style = MaterialTheme.typography.labelLarge.copy(textDirection = TextDirection.Unspecified),
                                textAlign = TextAlign.Center,
                            )
                        }
                    }
                }
            }
        }

        if (copy.footerLabel != null && copy.onFooterClick != null) {
            Spacer(modifier = Modifier.height(OsraTokens.spaces.xs))
            Button(
                onClick = copy.onFooterClick,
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
                    text = copy.footerLabel,
                    style = MaterialTheme.typography.labelLarge.copy(textDirection = TextDirection.Unspecified),
                    textAlign = TextAlign.Center,
                )
            }
        }
    }
}

/** One wording of the card for the first page and for the page behind the ongoing notice. */
internal fun transparencyCardCopy(context: Context): TransparencyCardCopy = TransparencyCardCopy(
    title = context.getString(R.string.c05_checks_title),
    badge = context.getString(R.string.c05_checks_badge),
    items = listOf(
        TransparencyItemCopy(
            title = context.getString(R.string.c05_checks_screen_time_title),
            subtitle = context.getString(R.string.c05_checks_screen_time_subtitle),
        ),
        TransparencyItemCopy(
            title = context.getString(R.string.c05_checks_apps_title),
            subtitle = context.getString(R.string.c05_checks_apps_subtitle),
        ),
        TransparencyItemCopy(
            title = context.getString(R.string.c05_checks_location_title),
            subtitle = context.getString(R.string.c05_checks_location_subtitle),
        ),
        TransparencyItemCopy(
            title = context.getString(R.string.c05_checks_messages_title),
            subtitle = context.getString(R.string.c05_checks_messages_subtitle),
        ),
        TransparencyItemCopy(
            title = context.getString(R.string.c05_checks_searches_title),
            subtitle = context.getString(R.string.c05_checks_searches_subtitle),
        ),
        TransparencyItemCopy(
            title = context.getString(R.string.c05_checks_websites_title),
            subtitle = context.getString(R.string.c05_checks_websites_subtitle),
        ),
    ),
)

/** The card on a page of its own (osra-security#219). The button scrolls after the text, so it never covers it. */
@Composable
internal fun OsraChecksPage(card: TransparencyCardCopy, close: String, onClose: () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(OsraTheme.LocalOsraPalette.current.page)
            .systemBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = OsraTokens.spaces.lg, vertical = OsraTokens.spaces.md),
        verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.md),
    ) {
        OsraTransparencyCard(card = card)
        Button(
            onClick = onClose,
            modifier = Modifier.fillMaxWidth().defaultMinSize(minHeight = OsraTokens.sizes.primaryButtonHeight),
            shape = RoundedCornerShape(OsraTheme.LocalOsraRadii.current.control),
            colors = ButtonDefaults.buttonColors(
                containerColor = OsraTheme.LocalOsraPalette.current.primary,
                contentColor = OsraTheme.LocalOsraPalette.current.onPrimary,
            ),
        ) {
            Text(
                text = close,
                style = MaterialTheme.typography.labelLarge.copy(textDirection = TextDirection.Unspecified),
            )
        }
    }
}

@Composable
private fun OsraTransparencyCard(
    card: TransparencyCardCopy,
    modifier: Modifier = Modifier,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    Surface(
        modifier = modifier
            .fillMaxWidth()
            .border(
                width = 1.dp,
                color = palette.cardBorder,
                shape = RoundedCornerShape(radii.card),
            ),
        color = palette.tint,
        shape = RoundedCornerShape(radii.card),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(OsraTokens.spaces.md),
            verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.sm),
        ) {
            // Beside each other at large text, the badge squeezes the title until words break in the middle.
            val stacked = LocalDensity.current.fontScale >= LARGE_TEXT_FONT_SCALE_THRESHOLD
            val title: @Composable (Modifier) -> Unit = { titleModifier ->
                Text(
                    text = card.title,
                    style = MaterialTheme.typography.titleMedium.copy(
                        textDirection = TextDirection.Unspecified,
                    ),
                    color = palette.ink,
                    fontWeight = FontWeight.SemiBold,
                    modifier = titleModifier,
                )
            }
            val badge: @Composable (Modifier) -> Unit = { badgeModifier ->
                Text(
                    text = card.badge,
                    style = MaterialTheme.typography.labelMedium.copy(
                        textDirection = TextDirection.Unspecified,
                    ),
                    color = palette.primary,
                    fontWeight = FontWeight.SemiBold,
                    modifier = badgeModifier,
                )
            }
            if (stacked) {
                title(Modifier.fillMaxWidth())
                badge(Modifier.fillMaxWidth())
            } else {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    title(Modifier.weight(1f))
                    badge(Modifier.padding(start = OsraTokens.spaces.sm))
                }
            }
            card.items.forEach { item ->
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.xxs),
                ) {
                    Text(
                        text = item.title,
                        style = MaterialTheme.typography.bodyLarge.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.ink,
                        fontWeight = FontWeight.Medium,
                    )
                    Text(
                        text = item.subtitle,
                        style = MaterialTheme.typography.bodySmall.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.muted,
                    )
                }
            }
        }
    }
}

/**
 * C-05 (#1208 B1, #1452): Step 2 of 3 pairing hand-off screen on [OsraTheme] tokens, matching the
 * welcome, permission, and agreement step chrome in light and dark mode, RTL, and 320/200%.
 * When a server is preset or scanned, the server field stays hidden; on debug builds without a
 * preset/scanned server ([PairingStepCopy.serverLabel] + [onServerChange]), an editable Server URL
 * field is shown; on non-debug builds without a preset/scanned server ([PairingStepCopy.serverGuidance]),
 * the screen guides the user to scan the parent's QR code instead of asking for a missing field.
 */
@Composable
fun OnboardingPairingStepScreen(
    copy: PairingStepCopy,
    code: String,
    onCodeChange: (String) -> Unit,
    onConnect: () -> Unit,
    onScanQr: () -> Unit,
    onCancelScan: (() -> Unit)? = null,
    isConnecting: Boolean = false,
    waitingMessage: String? = null,
    errorMessage: String? = null,
    serverUrl: String = "",
    onServerChange: ((String) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val scroll = rememberScrollState()

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(palette.page)
            .systemBarsPadding()
            .padding(horizontal = OsraTokens.spaces.xl, vertical = OsraTokens.spaces.lg),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(scroll),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.md),
        ) {
            OsraBrandMark(brandLabel = copy.brandLabel, compact = true)
            Box(
                modifier = Modifier
                    .clip(RoundedCornerShape(radii.bar))
                    .background(palette.tint)
                    .padding(horizontal = OsraTokens.spaces.md, vertical = OsraTokens.spaces.xs),
            ) {
                Text(
                    text = copy.stepBadge,
                    style = MaterialTheme.typography.labelMedium.copy(
                        textDirection = TextDirection.Unspecified,
                    ),
                    color = palette.primary,
                )
            }
            Text(
                text = copy.title,
                style = MaterialTheme.typography.headlineSmall.copy(
                    textDirection = TextDirection.Unspecified,
                ),
                color = palette.ink,
                textAlign = TextAlign.Center,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.fillMaxWidth(),
            )

            copy.removedNotice?.let { (title, text) ->
                Surface(
                    modifier = Modifier
                        .fillMaxWidth()
                        .border(
                            width = 1.dp,
                            color = palette.cardBorder,
                            shape = RoundedCornerShape(radii.card),
                        ),
                    color = palette.card,
                    shape = RoundedCornerShape(radii.card),
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(OsraTokens.spaces.md),
                        verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.xs),
                    ) {
                        Text(
                            text = title,
                            style = MaterialTheme.typography.titleMedium.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.ink,
                        )
                        Text(
                            text = text,
                            style = MaterialTheme.typography.bodyMedium.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.ink,
                        )
                    }
                }
            }

            copy.wipeNotice?.let { notice ->
                Surface(
                    modifier = Modifier
                        .fillMaxWidth()
                        .border(
                            width = 1.dp,
                            color = palette.danger,
                            shape = RoundedCornerShape(radii.card),
                        ),
                    color = palette.card,
                    shape = RoundedCornerShape(radii.card),
                ) {
                    Text(
                        text = notice,
                        style = MaterialTheme.typography.bodySmall.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.danger,
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(OsraTokens.spaces.md),
                    )
                }
            }

            Surface(
                modifier = Modifier
                    .fillMaxWidth()
                    .border(
                        width = 1.dp,
                        color = palette.cardBorder,
                        shape = RoundedCornerShape(radii.card),
                    ),
                color = palette.card,
                shape = RoundedCornerShape(radii.card),
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(OsraTokens.spaces.md),
                    verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.sm),
                ) {
                    val review = copy.scannedReview
                    if (review != null) {
                        Text(
                            text = review.title,
                            style = MaterialTheme.typography.titleMedium.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.ok,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = review.codeLine,
                            style = MaterialTheme.typography.bodyLarge.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.ink,
                            fontWeight = FontWeight.Medium,
                        )
                        Text(
                            text = review.checkLine,
                            style = MaterialTheme.typography.bodySmall.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.muted,
                        )
                    } else if (copy.serverGuidance != null) {
                        Text(
                            text = copy.serverGuidance,
                            style = MaterialTheme.typography.bodyLarge.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.ink,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    } else {
                        val serverLabel = copy.serverLabel
                        if (serverLabel != null && onServerChange != null) {
                            Text(
                                text = serverLabel,
                                style = MaterialTheme.typography.labelLarge.copy(
                                    textDirection = TextDirection.Unspecified,
                                ),
                                color = palette.ink,
                                fontWeight = FontWeight.Medium,
                            )
                            BasicTextField(
                                value = serverUrl,
                                onValueChange = onServerChange,
                                singleLine = true,
                                enabled = !isConnecting,
                                textStyle = MaterialTheme.typography.bodyLarge.copy(
                                    color = palette.ink,
                                    textDirection = TextDirection.Ltr,
                                ),
                                cursorBrush = SolidColor(palette.primary),
                                keyboardOptions = KeyboardOptions(
                                    keyboardType = KeyboardType.Uri,
                                    imeAction = ImeAction.Next,
                                ),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .defaultMinSize(minHeight = OsraTokens.sizes.primaryButtonHeight)
                                    .clip(RoundedCornerShape(radii.control))
                                    .background(palette.page)
                                    .border(
                                        width = 1.5.dp,
                                        color = if (errorMessage != null && serverUrl.isBlank()) palette.danger else palette.border,
                                        shape = RoundedCornerShape(radii.control),
                                    )
                                    .padding(
                                        horizontal = OsraTokens.spaces.md,
                                        vertical = OsraTokens.spaces.sm,
                                    ),
                                decorationBox = { innerTextField ->
                                    Box(
                                        modifier = Modifier.fillMaxWidth(),
                                        contentAlignment = Alignment.CenterStart,
                                    ) {
                                        if (serverUrl.isEmpty() && copy.serverHint != null) {
                                            Text(
                                                text = copy.serverHint,
                                                style = MaterialTheme.typography.bodyMedium.copy(
                                                    textDirection = TextDirection.Unspecified,
                                                ),
                                                color = palette.muted,
                                                modifier = Modifier.fillMaxWidth(),
                                            )
                                        }
                                        innerTextField()
                                    }
                                },
                            )
                        }
                        Text(
                            text = copy.codeLabel,
                            style = MaterialTheme.typography.labelLarge.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.ink,
                            fontWeight = FontWeight.Medium,
                        )
                        BasicTextField(
                            value = code,
                            onValueChange = { raw -> onCodeChange(raw.take(6)) },
                            singleLine = true,
                            enabled = !isConnecting,
                            textStyle = MaterialTheme.typography.titleLarge.copy(
                                color = palette.ink,
                                textDirection = TextDirection.Ltr,
                                fontWeight = FontWeight.SemiBold,
                            ),
                            cursorBrush = SolidColor(palette.primary),
                            keyboardOptions = KeyboardOptions(
                                keyboardType = KeyboardType.Number,
                                imeAction = ImeAction.Done,
                            ),
                            modifier = Modifier
                                .fillMaxWidth()
                                .defaultMinSize(minHeight = OsraTokens.sizes.primaryButtonHeight)
                                .clip(RoundedCornerShape(radii.control))
                                .background(palette.page)
                                .border(
                                    width = 1.5.dp,
                                    color = if (errorMessage != null) palette.danger else palette.border,
                                    shape = RoundedCornerShape(radii.control),
                                )
                                .padding(
                                    horizontal = OsraTokens.spaces.md,
                                    vertical = OsraTokens.spaces.sm,
                                ),
                            decorationBox = { innerTextField ->
                                Box(
                                    modifier = Modifier.fillMaxWidth(),
                                    contentAlignment = Alignment.CenterStart,
                                ) {
                                    if (code.isEmpty()) {
                                        Text(
                                            text = copy.codeHint,
                                            style = MaterialTheme.typography.bodyLarge.copy(
                                                textDirection = TextDirection.Unspecified,
                                            ),
                                            color = palette.muted,
                                            modifier = Modifier.fillMaxWidth(),
                                        )
                                    }
                                    innerTextField()
                                }
                            },
                        )
                    }

                    if (isConnecting || waitingMessage != null) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(OsraTokens.spaces.sm),
                        ) {
                            if (isConnecting) {
                                CircularProgressIndicator(
                                    modifier = Modifier.size(18.dp),
                                    strokeWidth = 2.dp,
                                    color = palette.primary,
                                )
                            }
                            waitingMessage?.let { msg ->
                                Text(
                                    text = msg,
                                    style = MaterialTheme.typography.bodySmall.copy(
                                        textDirection = TextDirection.Unspecified,
                                    ),
                                    color = palette.muted,
                                    modifier = Modifier.weight(1f),
                                )
                            }
                        }
                    }

                    errorMessage?.let { err ->
                        Text(
                            text = err,
                            style = MaterialTheme.typography.bodySmall.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.danger,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
            }
        }

        Spacer(modifier = Modifier.height(OsraTokens.spaces.md))

        Column(
            modifier = Modifier.fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.sm),
        ) {
            val review = copy.scannedReview
            if (review == null && copy.serverGuidance != null) {
                Button(
                    onClick = onScanQr,
                    enabled = !isConnecting,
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
                        text = copy.scanQrButton,
                        style = MaterialTheme.typography.labelLarge.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        maxLines = 2,
                        textAlign = TextAlign.Center,
                    )
                }
            } else {
                Button(
                    onClick = onConnect,
                    enabled = !isConnecting,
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
                        text = review?.confirmButton ?: copy.connectButton,
                        style = MaterialTheme.typography.labelLarge.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        maxLines = 2,
                        textAlign = TextAlign.Center,
                    )
                }

                if (review != null && onCancelScan != null) {
                    OutlinedButton(
                        onClick = onCancelScan,
                        enabled = !isConnecting,
                        modifier = Modifier
                            .fillMaxWidth()
                            .defaultMinSize(minHeight = OsraTokens.sizes.primaryButtonHeight),
                        shape = RoundedCornerShape(radii.control),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.ink),
                    ) {
                        Text(
                            text = review.cancelButton,
                            style = MaterialTheme.typography.labelLarge.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            maxLines = 2,
                            textAlign = TextAlign.Center,
                        )
                    }
                } else {
                    OutlinedButton(
                        onClick = onScanQr,
                        enabled = !isConnecting,
                        modifier = Modifier
                            .fillMaxWidth()
                            .defaultMinSize(minHeight = OsraTokens.sizes.primaryButtonHeight),
                        shape = RoundedCornerShape(radii.control),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.ink),
                    ) {
                        Text(
                            text = copy.scanQrButton,
                            style = MaterialTheme.typography.labelLarge.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            maxLines = 2,
                            textAlign = TextAlign.Center,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun OsraFamilyRulesCard(
    card: FamilyRulesCardCopy,
    modifier: Modifier = Modifier,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    Surface(
        modifier = modifier
            .fillMaxWidth()
            .border(
                width = 1.dp,
                color = palette.cardBorder,
                shape = RoundedCornerShape(radii.card),
            ),
        color = palette.card,
        shape = RoundedCornerShape(radii.card),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(OsraTokens.spaces.md),
            verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.sm),
        ) {
            card.items.forEach { item ->
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.xxs),
                ) {
                    Text(
                        text = item.label,
                        style = MaterialTheme.typography.bodySmall.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.muted,
                    )
                    Text(
                        text = item.value,
                        style = MaterialTheme.typography.bodyLarge.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.ink,
                        fontWeight = FontWeight.Medium,
                    )
                }
            }
        }
    }
}

/**
 * #1340 UI/UX Bureau ruling (b): at large text sizes (`fontScale >= 1.5f`), the C-05 agreement screen
 * drops its pinned footer and scrolls as a single vertical column so no line clips against a split
 * scroll viewport edge and Finish sits cleanly at the bottom of the scroll.
 */
internal fun agreementUsesSingleScroll(fontScale: Float): Boolean =
    fontScale >= LARGE_TEXT_FONT_SCALE_THRESHOLD

/**
 * C-05 (#1179, Pick 0 — agreement last): Final family rules agreement screen shown after pairing
 * and required grants are complete, right before opening the child home screen.
 */
@Composable
fun OnboardingFamilyAgreementScreen(
    copy: FamilyAgreementCopy,
    onGrantCallSms: (() -> Unit)? = null,
    onFinish: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val scroll = rememberScrollState()
    val singleScroll = agreementUsesSingleScroll(LocalDensity.current.fontScale)
    val doneLine: @Composable () -> Unit = {
        copy.optionalCallSmsDone?.let { done ->
            Text(
                text = done,
                style = MaterialTheme.typography.bodySmall.copy(
                    textDirection = TextDirection.Unspecified,
                ),
                color = palette.ink,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
    val finishButton: @Composable () -> Unit = {
        Button(
            onClick = onFinish,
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
                text = copy.finishButton,
                style = MaterialTheme.typography.labelLarge.copy(
                    textDirection = TextDirection.Unspecified,
                ),
                textAlign = TextAlign.Center,
            )
        }
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(palette.page)
            .systemBarsPadding()
            .padding(horizontal = OsraTokens.spaces.xl, vertical = OsraTokens.spaces.lg),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(scroll),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.md),
        ) {
            OsraBrandMark(brandLabel = copy.brandLabel, compact = true)
            Box(
                modifier = Modifier
                    .clip(RoundedCornerShape(radii.bar))
                    .background(palette.tint)
                    .padding(horizontal = OsraTokens.spaces.md, vertical = OsraTokens.spaces.xs),
            ) {
                Text(
                    text = copy.stepBadge,
                    style = MaterialTheme.typography.labelMedium.copy(
                        textDirection = TextDirection.Unspecified,
                    ),
                    color = palette.primary,
                )
            }
            Text(
                text = copy.title,
                style = MaterialTheme.typography.headlineSmall.copy(
                    textDirection = TextDirection.Unspecified,
                ),
                color = palette.ink,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
            Text(
                text = copy.body,
                style = MaterialTheme.typography.bodyMedium.copy(
                    textDirection = TextDirection.Unspecified,
                ),
                color = palette.muted,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
            Text(
                text = copy.progressLine,
                style = MaterialTheme.typography.bodySmall.copy(
                    textDirection = TextDirection.Unspecified,
                ),
                color = palette.ok,
                fontWeight = FontWeight.Medium,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
            copy.rulesCard?.takeIf { it.items.isNotEmpty() }?.let { card ->
                OsraFamilyRulesCard(card = card)
            }
            copy.captureNotice?.let { notice ->
                Text(
                    text = notice,
                    style = MaterialTheme.typography.bodySmall.copy(
                        textDirection = TextDirection.Unspecified,
                    ),
                    color = palette.muted,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            if (copy.optionalCallSmsPrompt != null && copy.optionalCallSmsButton != null && onGrantCallSms != null) {
                Surface(
                    modifier = Modifier
                        .fillMaxWidth()
                        .border(
                            width = 1.dp,
                            color = palette.cardBorder,
                            shape = RoundedCornerShape(radii.card),
                        ),
                    color = palette.card,
                    shape = RoundedCornerShape(radii.card),
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(OsraTokens.spaces.md),
                        verticalArrangement = Arrangement.spacedBy(OsraTokens.spaces.sm),
                    ) {
                        Text(
                            text = copy.optionalCallSmsPrompt,
                            style = MaterialTheme.typography.bodySmall.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.muted,
                        )
                        OutlinedButton(
                            onClick = onGrantCallSms,
                            modifier = Modifier
                                .fillMaxWidth()
                                .defaultMinSize(minHeight = OsraTokens.sizes.primaryButtonHeight),
                            shape = RoundedCornerShape(radii.control),
                            colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.ink),
                        ) {
                            Text(
                                text = copy.optionalCallSmsButton,
                                style = MaterialTheme.typography.labelLarge.copy(
                                    textDirection = TextDirection.Unspecified,
                                ),
                                textAlign = TextAlign.Center,
                            )
                        }
                    }
                }
            }
            if (singleScroll) {
                doneLine()
                finishButton()
            }
        }

        if (!singleScroll) {
            doneLine()
            Spacer(modifier = Modifier.height(OsraTokens.spaces.md))
            finishButton()
        }
    }
}
