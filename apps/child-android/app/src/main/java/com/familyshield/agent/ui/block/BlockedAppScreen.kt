package com.familyshield.agent.ui.block

import androidx.annotation.DrawableRes
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.familyshield.agent.R
import com.familyshield.agent.enforcement.AccessRequestUiState
import com.familyshield.agent.ui.brand.OsraBrandTile
import com.familyshield.agent.ui.brand.OsraButtonIcon
import com.familyshield.agent.ui.brand.OsraSloganFooter
import com.familyshield.agent.ui.theme.OsraTheme
import com.familyshield.agent.ui.theme.OsraTokens

/** One app entry inside the C-02 "Still open for you" card. */
data class StillOpenAppUi(
    val packageId: String?,
    val label: String,
    /** "Always open": read by TalkBack; the card's heading says it to everyone else. */
    val badge: String,
    val icon: ImageBitmap? = null,
)

/** Localised copy for C-02 Time's up / blocked (#1179). Every string is resolved from XML resources. */
data class BlockedAppCopy(
    val brandLabel: String,
    val reasonPill: String,
    /** Stands in for [appIcon] when the phone cannot give one. */
    val monogram: String,
    val appIcon: ImageBitmap? = null,
    val headline: String,
    val subtitle: String,
    val backAgainLabel: String,
    val backAtValue: String?,
    val stillOpenLabel: String,
    val stillOpenApps: List<StillOpenAppUi>,
    val primaryRequestLabel: String,
    val requestSentTitle: String,
    val requestWaitingLine: String,
    val requestDeniedTitle: String = "",
    val requestDeniedLine: String = "",
    val callParentLabel: String,
    val seeMyRulesLabel: String,
    val sendSosLabel: String,
    val exitHomeLabel: String,
    val emergencyNote: String,
    val rulesSheetTitle: String,
    val rulesSheetLines: List<String>,
    val rulesSheetEmpty: String,
    val rulesSheetClose: String,
    val slogan: String = "",
    val domain: String = "",
)

/**
 * C-02 Time's up / app blocked screen (#1179).
 *
 * Calm, honest full screen using OSRA design tokens (light + dark), supporting 320 px / 200% font
 * scale via scrolling and responsive stacking, with:
 * - exact rule reason pill + paused headline + factual subtitle (never generic "Time's up"),
 * - the paused app's own icon, and its return time right under the name, only when a deterministic one exists
 *   (later of all active rules),
 * - "Still open for you" as app pictures (always-allowed apps + Messages and calls),
 * - G3-compliant primary CTA ("Ask for 15 more minutes of screen time" for daily limit only;
 *   "Ask to open {app}" for every other reason),
 * - "Call a parent" + "See my rules" (in-screen rules summary sheet),
 * - calm outlined "Send SOS to my parents" row (Build Condition 5 / Karim 26 Nov 10:27 — never red),
 * - "Exit to Home screen" + plain "Emergency calls always work" note.
 */
@Composable
fun BlockedAppScreen(
    copy: BlockedAppCopy,
    onPrimaryRequest: () -> Unit,
    onOpenAllowedApp: (String?) -> Unit,
    onCallParent: () -> Unit,
    onSendSos: () -> Unit,
    onExitHome: () -> Unit,
    opensExternalAskScreen: Boolean = false,
    requestState: AccessRequestUiState? = null,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val spaces = OsraTokens.spaces
    val fontScale = LocalDensity.current.fontScale

    var localRequestSent by remember { mutableStateOf(false) }
    val effectiveRequestState = requestState
        ?: if (localRequestSent) AccessRequestUiState.WAITING else AccessRequestUiState.IDLE
    var showRulesDialog by remember { mutableStateOf(false) }

    Surface(
        modifier = Modifier.fillMaxSize(),
        color = palette.page,
        contentColor = palette.ink,
    ) {
        BoxWithConstraints(
            modifier = Modifier
                .fillMaxSize()
                .windowInsetsPadding(WindowInsets.safeDrawing),
        ) {
            val compactLayout = maxWidth < 360.dp || fontScale >= 1.5f
            val viewportHeight = maxHeight
            val cardShape = RoundedCornerShape(radii.card)
            val controlShape = RoundedCornerShape(radii.control)
            val cardBorder = if (palette.cardBorder == OsraTheme.Transparent) {
                null
            } else {
                BorderStroke(1.dp, palette.cardBorder)
            }

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .heightIn(min = viewportHeight)
                    .padding(horizontal = spaces.lg, vertical = spaces.lg),
                verticalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(spaces.lg),
                ) {
                    // Top bar: brand icon tile + brand label + exact reason pill (stacks gracefully on 320px/200%).
                    if (compactLayout) {
                        Column(
                            modifier = Modifier.fillMaxWidth(),
                            verticalArrangement = Arrangement.spacedBy(spaces.sm),
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(spaces.sm),
                            ) {
                                OsraBrandTile(size = 32.dp, cornerRadius = 9.dp)
                                Text(
                                    text = copy.brandLabel,
                                    style = MaterialTheme.typography.titleMedium.copy(
                                        fontWeight = FontWeight.Bold,
                                        textDirection = TextDirection.Unspecified,
                                    ),
                                    color = palette.primary,
                                )
                            }
                            ReasonPill(text = copy.reasonPill)
                        }
                    } else {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(spaces.sm),
                            ) {
                                OsraBrandTile(size = 32.dp, cornerRadius = 9.dp)
                                Text(
                                    text = copy.brandLabel,
                                    style = MaterialTheme.typography.titleMedium.copy(
                                        fontWeight = FontWeight.Bold,
                                        textDirection = TextDirection.Unspecified,
                                    ),
                                    color = palette.primary,
                                )
                            }
                            ReasonPill(text = copy.reasonPill)
                        }
                    }

                    // Calm hero: the app's own picture + paused headline + when it is back + factual subtitle.
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(top = spaces.xs),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(spaces.sm),
                    ) {
                        PausedAppPicture(
                            icon = copy.appIcon,
                            monogram = copy.monogram,
                            comesBack = !copy.backAtValue.isNullOrBlank(),
                        )
                        Text(
                            text = copy.headline,
                            style = MaterialTheme.typography.headlineMedium.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.ink,
                            textAlign = TextAlign.Center,
                        )
                        // Shown only when a deterministic return time exists. TalkBack hears "Back again" first.
                        if (!copy.backAtValue.isNullOrBlank()) {
                            Text(
                                text = copy.backAtValue,
                                modifier = Modifier.semantics {
                                    contentDescription = "${copy.backAgainLabel} ${copy.backAtValue}"
                                },
                                style = MaterialTheme.typography.titleMedium.copy(
                                    textDirection = TextDirection.Unspecified,
                                ),
                                color = palette.primary,
                                textAlign = TextAlign.Center,
                            )
                        }
                        Text(
                            text = copy.subtitle,
                            style = MaterialTheme.typography.bodyMedium.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.muted,
                            textAlign = TextAlign.Center,
                        )
                    }

                    // "Still open for you" — always-allowed apps + Messages and calls.
                    Surface(
                        modifier = Modifier.fillMaxWidth(),
                        shape = cardShape,
                        color = palette.card,
                        border = cardBorder,
                    ) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(spaces.lg),
                            verticalArrangement = Arrangement.spacedBy(spaces.sm),
                        ) {
                            Text(
                                text = copy.stillOpenLabel,
                                style = MaterialTheme.typography.labelMedium.copy(
                                    fontWeight = FontWeight.SemiBold,
                                    textDirection = TextDirection.Unspecified,
                                ),
                                color = palette.muted,
                            )
                            // Three pictures in a row; one under the other when the names need the width.
                            copy.stillOpenApps.chunked(if (compactLayout) 1 else 3).forEach { rowApps ->
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.spacedBy(spaces.sm, Alignment.CenterHorizontally),
                                ) {
                                    rowApps.forEach { item ->
                                        StillOpenApp(
                                            item = item,
                                            asRow = compactLayout,
                                            modifier = if (compactLayout) Modifier.fillMaxWidth() else Modifier.weight(1f),
                                            onClick = { onOpenAllowedApp(item.packageId) },
                                        )
                                    }
                                }
                            }
                        }
                    }
                }

                // Bottom action stack: Primary CTA -> Call/Rules -> Calm SOS row -> Exit + emergency note.
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(top = spaces.xl),
                    verticalArrangement = Arrangement.spacedBy(spaces.md),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    when (effectiveRequestState) {
                        AccessRequestUiState.WAITING -> {
                            Surface(
                                modifier = Modifier.fillMaxWidth(),
                                shape = controlShape,
                                color = palette.tint,
                                border = BorderStroke(1.dp, palette.ok),
                            ) {
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = spaces.lg, vertical = spaces.md),
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.spacedBy(spaces.xxs),
                                ) {
                                    Text(
                                        text = copy.requestSentTitle,
                                        style = MaterialTheme.typography.labelLarge.copy(
                                            textDirection = TextDirection.Unspecified,
                                        ),
                                        color = palette.ok,
                                        textAlign = TextAlign.Center,
                                    )
                                    Text(
                                        text = copy.requestWaitingLine,
                                        style = MaterialTheme.typography.bodySmall.copy(
                                            textDirection = TextDirection.Unspecified,
                                        ),
                                        color = palette.muted,
                                        textAlign = TextAlign.Center,
                                    )
                                }
                            }
                        }
                        AccessRequestUiState.DENIED -> {
                            Surface(
                                modifier = Modifier.fillMaxWidth(),
                                shape = controlShape,
                                color = palette.warnContainer,
                                contentColor = palette.onWarnContainer,
                            ) {
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = spaces.lg, vertical = spaces.md),
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.spacedBy(spaces.xxs),
                                ) {
                                    Text(
                                        text = copy.requestDeniedTitle,
                                        style = MaterialTheme.typography.labelLarge.copy(
                                            textDirection = TextDirection.Unspecified,
                                        ),
                                        textAlign = TextAlign.Center,
                                    )
                                    Text(
                                        text = copy.requestDeniedLine,
                                        style = MaterialTheme.typography.bodySmall.copy(
                                            textDirection = TextDirection.Unspecified,
                                        ),
                                        textAlign = TextAlign.Center,
                                    )
                                }
                            }
                        }
                        AccessRequestUiState.IDLE -> {
                            Button(
                                onClick = {
                                    onPrimaryRequest()
                                    if (!opensExternalAskScreen && requestState == null) {
                                        localRequestSent = true
                                    }
                                },
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = OsraTokens.sizes.primaryButtonHeight),
                                shape = controlShape,
                                colors = ButtonDefaults.buttonColors(
                                    containerColor = palette.primary,
                                    contentColor = palette.onPrimary,
                                ),
                            ) {
                                Text(
                                    text = copy.primaryRequestLabel,
                                    style = MaterialTheme.typography.labelLarge.copy(
                                        textDirection = TextDirection.Unspecified,
                                    ),
                                    textAlign = TextAlign.Center,
                                )
                            }
                        }
                    }

                    // Secondary actions: Call a parent + See my rules (stacked on narrow/200%).
                    if (compactLayout) {
                        Column(
                            modifier = Modifier.fillMaxWidth(),
                            verticalArrangement = Arrangement.spacedBy(spaces.sm),
                        ) {
                            SecondaryActionButton(
                                label = copy.callParentLabel,
                                iconRes = R.drawable.ic_kids_phone_24,
                                shape = controlShape,
                                modifier = Modifier.fillMaxWidth(),
                                onClick = onCallParent,
                            )
                            SecondaryActionButton(
                                label = copy.seeMyRulesLabel,
                                iconRes = R.drawable.ic_kids_routine_24,
                                shape = controlShape,
                                modifier = Modifier.fillMaxWidth(),
                                onClick = { showRulesDialog = true },
                            )
                        }
                    } else {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(spaces.sm),
                        ) {
                            SecondaryActionButton(
                                label = copy.callParentLabel,
                                iconRes = R.drawable.ic_kids_phone_24,
                                shape = controlShape,
                                modifier = Modifier.weight(1f),
                                onClick = onCallParent,
                            )
                            SecondaryActionButton(
                                label = copy.seeMyRulesLabel,
                                iconRes = R.drawable.ic_kids_routine_24,
                                shape = controlShape,
                                modifier = Modifier.weight(1f),
                                onClick = { showRulesDialog = true },
                            )
                        }
                    }

                    // Calm SOS row (Build Condition 5 / F5, Karim 26 Nov 10:27 — NEVER a red button).
                    OutlinedButton(
                        onClick = onSendSos,
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp),
                        shape = controlShape,
                        border = BorderStroke(1.dp, palette.border),
                        colors = ButtonDefaults.outlinedButtonColors(
                            containerColor = palette.card,
                            contentColor = palette.ink,
                        ),
                    ) {
                        OsraButtonIcon(R.drawable.ic_kids_sos_help_24)
                        Text(
                            text = copy.sendSosLabel,
                            style = MaterialTheme.typography.labelLarge.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            textAlign = TextAlign.Center,
                        )
                    }

                    TextButton(
                        onClick = onExitHome,
                        modifier = Modifier.heightIn(min = 48.dp),
                    ) {
                        Text(
                            text = copy.exitHomeLabel,
                            style = MaterialTheme.typography.labelLarge.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.primary,
                            textAlign = TextAlign.Center,
                        )
                    }

                    Text(
                        text = copy.emergencyNote,
                        style = MaterialTheme.typography.bodySmall.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.muted,
                        textAlign = TextAlign.Center,
                    )
                    if (copy.slogan.isNotBlank() || copy.domain.isNotBlank()) {
                        Spacer(modifier = Modifier.height(spaces.sm))
                        OsraSloganFooter(
                            slogan = copy.slogan,
                            domain = copy.domain,
                        )
                    }
                }
            }
        }
    }

    if (showRulesDialog) {
        AlertDialog(
            onDismissRequest = { showRulesDialog = false },
            containerColor = palette.card,
            titleContentColor = palette.ink,
            textContentColor = palette.ink,
            title = {
                Text(
                    text = copy.rulesSheetTitle,
                    style = MaterialTheme.typography.titleMedium.copy(
                        textDirection = TextDirection.Unspecified,
                    ),
                )
            },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(spaces.sm)) {
                    if (copy.rulesSheetLines.isEmpty()) {
                        Text(
                            text = copy.rulesSheetEmpty,
                            style = MaterialTheme.typography.bodyMedium.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.muted,
                        )
                    } else {
                        copy.rulesSheetLines.forEach { line ->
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
            },
            confirmButton = {
                TextButton(
                    onClick = { showRulesDialog = false },
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text(
                        text = copy.rulesSheetClose,
                        color = palette.primary,
                    )
                }
            },
        )
    }
}

@Composable
private fun ReasonPill(text: String) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val spaces = OsraTokens.spaces
    Surface(
        shape = RoundedCornerShape(radii.control),
        color = palette.warnContainer,
        contentColor = palette.onWarnContainer,
    ) {
        Text(
            text = text,
            modifier = Modifier.padding(horizontal = spaces.md, vertical = spaces.xs),
            style = MaterialTheme.typography.bodySmall.copy(
                fontWeight = FontWeight.SemiBold,
                textDirection = TextDirection.Unspecified,
            ),
        )
    }
}

/** The paused app's own picture, with a clock when it comes back by itself. */
@Composable
private fun PausedAppPicture(icon: ImageBitmap?, monogram: String, comesBack: Boolean) {
    val palette = OsraTheme.LocalOsraPalette.current
    val spaces = OsraTokens.spaces
    Box(modifier = Modifier.padding(end = spaces.md, bottom = spaces.sm, start = spaces.md)) {
        AppPicture(icon = icon, monogram = monogram, size = 84.dp)
        if (comesBack) {
            Box(
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .offset(x = spaces.md, y = spaces.sm)
                    .size(42.dp)
                    .clip(CircleShape)
                    .background(palette.page)
                    .padding(spaces.xs)
                    .clip(CircleShape)
                    .background(palette.warnContainer),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    painter = painterResource(id = R.drawable.ic_kids_clock_24),
                    contentDescription = null,
                    tint = palette.onWarnContainer,
                    modifier = Modifier.size(22.dp),
                )
            }
        }
    }
}

@Composable
private fun AppPicture(icon: ImageBitmap?, monogram: String, size: Dp) {
    val palette = OsraTheme.LocalOsraPalette.current
    val shape = RoundedCornerShape(size / 4)
    if (icon != null) {
        Image(bitmap = icon, contentDescription = null, modifier = Modifier.size(size).clip(shape))
    } else {
        Box(
            modifier = Modifier.size(size).clip(shape).background(palette.tint),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = monogram,
                style = MaterialTheme.typography.headlineMedium.copy(
                    // Sized in dp: the picture does not grow with the text, so a letter that did would be cut off.
                    fontSize = with(LocalDensity.current) { (size / 2.4f).toSp() },
                    lineHeight = with(LocalDensity.current) { (size / 1.8f).toSp() },
                ),
                color = palette.primary,
            )
        }
    }
}

@Composable
private fun StillOpenApp(item: StillOpenAppUi, asRow: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val spaces = OsraTokens.spaces
    val picture: @Composable () -> Unit = {
        if (item.packageId == null) {
            Box(
                modifier = Modifier
                    .size(52.dp)
                    .clip(RoundedCornerShape(13.dp))
                    .background(palette.tint),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    painter = painterResource(id = R.drawable.ic_kids_chat_24),
                    contentDescription = null,
                    tint = palette.primary,
                    modifier = Modifier.size(28.dp),
                )
            }
        } else {
            val letter = item.label.firstOrNull { it.isLetterOrDigit() }?.uppercaseChar()?.toString().orEmpty()
            AppPicture(icon = item.icon, monogram = letter, size = 52.dp)
        }
    }
    val name: @Composable (Modifier, TextAlign) -> Unit = { nameModifier, align ->
        Text(
            text = item.label,
            modifier = nameModifier,
            style = MaterialTheme.typography.labelMedium.copy(textDirection = TextDirection.Unspecified),
            color = palette.ink,
            textAlign = align,
        )
    }
    val tapModifier = modifier
        .clip(RoundedCornerShape(radii.control))
        .clickable(role = Role.Button, onClick = onClick)
        .semantics { stateDescription = item.badge }
        .padding(spaces.xs)
    if (asRow) {
        Row(
            modifier = tapModifier,
            horizontalArrangement = Arrangement.spacedBy(spaces.md),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            picture()
            name(Modifier.weight(1f), TextAlign.Start)
        }
    } else {
        Column(
            modifier = tapModifier,
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(spaces.xs),
        ) {
            picture()
            name(Modifier, TextAlign.Center)
        }
    }
}

@Composable
private fun SecondaryActionButton(
    label: String,
    @DrawableRes iconRes: Int,
    shape: RoundedCornerShape,
    modifier: Modifier,
    onClick: () -> Unit,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    OutlinedButton(
        onClick = onClick,
        modifier = modifier.heightIn(min = 48.dp),
        shape = shape,
        contentPadding = PaddingValues(horizontal = OsraTokens.spaces.sm, vertical = OsraTokens.spaces.sm),
        border = BorderStroke(1.dp, palette.border),
        colors = ButtonDefaults.outlinedButtonColors(
            containerColor = palette.raised,
            contentColor = palette.ink,
        ),
    ) {
        OsraButtonIcon(iconRes)
        Text(
            text = label,
            style = MaterialTheme.typography.labelLarge.copy(
                textDirection = TextDirection.Unspecified,
            ),
            textAlign = TextAlign.Center,
        )
    }
}
