package com.familyshield.agent.ui.home

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.familyshield.agent.R
import com.familyshield.agent.ui.request.AskDurationOptionUi
import com.familyshield.agent.ui.request.DurationTile
import com.familyshield.agent.ui.theme.OsraTheme
import com.familyshield.agent.ui.theme.OsraTokens

/** The amount already picked when the Requests tab opens. */
private const val DEFAULT_REQUEST_MINUTES = 15

/** From this text scale on, tiles stand below each other and SOS stays above the tabs. */
private const val LARGE_TEXT_SCALE = 1.5f

/** The sign in front of a button's words. */
private val BUTTON_ICON_SIZE = 20.dp

/** The three child tabs on C-01 (#1179). */
enum class ChildHomeTab { TODAY, REQUESTS, MESSAGES }

/** One decision item shown in the C-01 Messages tab / Today latest preview (G10). */
data class ChildDecisionItemUi(
    val title: String,
    val subtitle: String,
    val badge: String,
)

/** One per-app activity total shown inside the "My activity" dialog. */
data class ChildActivityItemUi(
    val appName: String,
    val durationText: String,
)

/**
 * A parent's "more time" answer, for the last of the three steps on the Requests tab.
 * [ChildHomePolicy.isAnswerTo] decides whether it answers the request the child just sent.
 */
data class ChildTimeAnswerUi(
    val receivedAtMs: Long,
    val title: String,
    val line: String,
    /** Under the third step ("+30 min"); null when the amount is not one of the three a child can ask for. */
    val amountLabel: String?,
)

/** Full localised view model for C-01 Child home + C-01-RTL (#1179). */
data class ChildHomeCopy(
    val avatarInitial: String,
    val headerTitle: String,
    val callParentLabel: String,
    val windDownBanner: String?,
    val hasDailyLimit: Boolean,
    val ringNumber: String,
    val ringUnit: String,
    val ringFraction: Float,
    val timeLeftHeadline: String,
    val usedOfLimitLine: String,
    val askMoreTimeLabel: String,
    val nextLabel: String,
    /** The full sentence: shown when no routine is coming, and read by TalkBack when one is. */
    val nextRoutineLine: String,
    /** Name and `HH:mm` of the next routine for its sign; null when none is left today. */
    val nextRoutineName: String? = null,
    val nextRoutineTime: String? = null,
    val bedtimeLabel: String,
    val bedtimeValue: String?,
    val pendingTitle: String?,
    val pendingSentLine: String?,
    val pendingBadge: String?,
    val pendingIsWaiting: Boolean,
    /** When the pending "more time" request was sent; null when there is none or it asks for something else. */
    val pendingTimeSentAtMs: Long? = null,
    val latestTimeAnswer: ChildTimeAnswerUi? = null,
    val latestSectionLabel: String,
    val seeAllLabel: String,
    val latestDecision: ChildDecisionItemUi?,
    val whatAdultsSeeTitle: String,
    val whatAdultsSeeSubtitle: String,
    /** #1374: reopens the child notice at any time (legal pack, Schedule 4.3). */
    val childNoticeTitle: String,
    val childNoticeSubtitle: String,
    val myActivityTitle: String,
    val myActivitySubtitle: String,
    val openLabel: String,
    val sendSosLabel: String,
    /** The part of [sendSosLabel] that may be shortened when the button stands above the tabs. */
    val sendSosName: String,
    val tabTodayLabel: String,
    val tabRequestsLabel: String,
    val tabMessagesLabel: String,
    val requestsHeaderTitle: String,
    val requestsGoesToLine: String,
    val requestQuestionLabel: String,
    val requestOptions: List<AskDurationOptionUi>,
    val requestPreviewEyebrow: String,
    val requestSendLabel: String,
    val requestSendingLabel: String,
    val requestWaitingLabel: String,
    /** Under the third step of the request until the answer brings its own words. */
    val requestAnswerLabel: String = "",
    val requestsDisabledLine: String,
    val requestFailedLine: String = "",
    val messagesHeaderTitle: String,
    val messagesEmptyLine: String,
    val allDecisions: List<ChildDecisionItemUi>,
    val transparencyLines: List<String>,
    val openDeviceSetupLabel: String,
    /**
     * #1304: the parent's own row on the Today tab ("Parent settings", "Re-pair or remove protection (parent PIN)").
     * It opens the same device-setup screen as [openDeviceSetupLabel]; every action there asks for the parent PIN.
     * Empty hides the row.
     */
    val parentSettingsTitle: String = "",
    val parentSettingsSubtitle: String = "",
    /**
     * #1647 Item A: compact row shown on Child Home only when the last setup page (Step 3 of 3) was
     * left unfinished or required grants are still missing. Tapping asks for the parent PIN first.
     */
    val finishSetupTitle: String = "",
    val finishSetupSubtitle: String = "",
    /**
     * #1799: calm in-app "Update ready" card shown on Child Home when a verified Child Full update
     * APK is ready for one-tap system install (reuses existing #1813 strings; empty hides the card).
     */
    val updateReadyTitle: String = "",
    val updateReadyBody: String = "",
    val updateReadyButtonLabel: String = "",
    val activityItems: List<ChildActivityItemUi>,
    val activityEmptyLine: String,
    val dialogCloseLabel: String,
)

/**
 * C-01 Child home + C-01-RTL (#1179).
 *
 * Uses OSRA tokens exclusively (`LocalOsraPalette`, `LocalOsraRadii`, `OsraTokens.spaces`),
 * adapts seamlessly to light/dark and RTL mirroring, supports 320 px / 200% font scale via
 * scrolling and responsive stacking, keeps 48 dp+ touch targets, hides "note from parents" (G10),
 * uses the shared G5 ring formula, and keeps SOS as a calm outlined row (never red — F5).
 */
@Composable
fun ChildHomeScreen(
    copy: ChildHomeCopy,
    onCallParent: () -> Unit,
    onRequestMoreTime: (Int) -> Unit,
    onSendSos: () -> Unit,
    onOpenDeviceSetup: () -> Unit,
    onFinishSetup: () -> Unit = onOpenDeviceSetup,
    onInstallUpdate: () -> Unit = {},
    onOpenChildNotice: () -> Unit = {},
    requestSendState: TimeRequestSendState = TimeRequestSendState.IDLE,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val spaces = OsraTokens.spaces
    val fontScale = LocalDensity.current.fontScale
    val sosStaysInView = fontScale >= LARGE_TEXT_SCALE

    var activeTab by remember { mutableStateOf(ChildHomeTab.TODAY) }
    var showTransparencyDialog by remember { mutableStateOf(false) }
    var showActivityDialog by remember { mutableStateOf(false) }
    var selectedRequestMinutes by remember { mutableIntStateOf(DEFAULT_REQUEST_MINUTES) }
    // The request this visit is following. The stored request is cleared the moment an answer arrives, so the
    // time it was sent is kept here to tell that answer from an older one.
    var followedRequestAtMs by remember { mutableStateOf<Long?>(null) }
    var followedSentLine by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(copy.pendingTimeSentAtMs) {
        copy.pendingTimeSentAtMs?.let {
            followedRequestAtMs = it
            followedSentLine = copy.pendingSentLine
        }
    }
    val timeAnswer = copy.latestTimeAnswer?.takeIf {
        copy.pendingTitle.isNullOrBlank() && ChildHomePolicy.isAnswerTo(followedRequestAtMs, it.receivedAtMs)
    }

    val cardShape = RoundedCornerShape(radii.card)
    val controlShape = RoundedCornerShape(radii.control)
    val cardBorder = if (palette.cardBorder == OsraTheme.Transparent) {
        null
    } else {
        BorderStroke(1.dp, palette.cardBorder)
    }

    Surface(
        modifier = Modifier.fillMaxSize(),
        color = palette.page,
        contentColor = palette.ink,
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .windowInsetsPadding(WindowInsets.safeDrawing),
        ) {
            BoxWithConstraints(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth(),
            ) {
                val compact = maxWidth < 360.dp || fontScale >= LARGE_TEXT_SCALE
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .verticalScroll(rememberScrollState())
                        .padding(horizontal = spaces.lg, vertical = spaces.lg),
                    verticalArrangement = Arrangement.spacedBy(spaces.lg),
                ) {
                    when (activeTab) {
                        ChildHomeTab.TODAY -> TodayTabContent(
                            copy = copy,
                            compact = compact,
                            cardShape = cardShape,
                            controlShape = controlShape,
                            cardBorder = cardBorder,
                            onCallParent = onCallParent,
                            onAskMoreTime = { activeTab = ChildHomeTab.REQUESTS },
                            onSeeAllMessages = { activeTab = ChildHomeTab.MESSAGES },
                            onOpenTransparency = { showTransparencyDialog = true },
                            onOpenActivity = { showActivityDialog = true },
                            onSendSos = onSendSos,
                            showSos = !sosStaysInView,
                            onOpenParentSettings = onOpenDeviceSetup,
                            onFinishSetup = onFinishSetup,
                            onInstallUpdate = onInstallUpdate,
                            onOpenChildNotice = onOpenChildNotice,
                        )
                        ChildHomeTab.REQUESTS -> RequestsTabContent(
                            copy = copy,
                            compact = compact,
                            cardShape = cardShape,
                            controlShape = controlShape,
                            cardBorder = cardBorder,
                            requestSendState = requestSendState,
                            selectedMinutes = selectedRequestMinutes,
                            onSelectMinutes = { selectedRequestMinutes = it },
                            timeAnswer = timeAnswer,
                            answeredSentLine = followedSentLine,
                            onRequestMoreTime = onRequestMoreTime,
                        )
                        ChildHomeTab.MESSAGES -> MessagesTabContent(
                            copy = copy,
                            cardShape = cardShape,
                            cardBorder = cardBorder,
                        )
                    }
                }
            }

            // With large text the page is several screens long, so SOS leaves the page and stays above the tabs.
            if (sosStaysInView && activeTab == ChildHomeTab.TODAY) {
                Column(modifier = Modifier.padding(horizontal = spaces.lg, vertical = spaces.sm)) {
                    PinnedSosRow(label = copy.sendSosLabel, name = copy.sendSosName, shape = controlShape, onClick = onSendSos)
                }
            }

            // Bottom 3-tab bar: Today / Requests / Messages (64 dp, mirrors automatically in RTL).
            Surface(
                modifier = Modifier.fillMaxWidth(),
                color = palette.card,
                border = cardBorder,
            ) {
                Column(modifier = Modifier.fillMaxWidth()) {
                    HorizontalDivider(color = palette.line, thickness = 1.dp)
                    val tabLabels = listOf(copy.tabTodayLabel, copy.tabRequestsLabel, copy.tabMessagesLabel)
                    var barWidth by remember { mutableIntStateOf(0) }
                    val tabLabelScale = rememberTabLabelScale(tabLabels, barWidth)
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .onSizeChanged { barWidth = it.width }
                            .heightIn(min = OsraTokens.sizes.bottomBarHeight)
                            .padding(horizontal = spaces.sm, vertical = spaces.xs)
                            // TalkBack then says "1 of 3" with a tab.
                            .selectableGroup(),
                        horizontalArrangement = Arrangement.SpaceEvenly,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        BottomTabButton(
                            label = copy.tabTodayLabel,
                            iconRes = R.drawable.ic_kids_home_24,
                            labelScale = tabLabelScale,
                            selected = activeTab == ChildHomeTab.TODAY,
                            shape = controlShape,
                            modifier = Modifier.weight(1f),
                            onClick = { activeTab = ChildHomeTab.TODAY },
                        )
                        BottomTabButton(
                            label = copy.tabRequestsLabel,
                            iconRes = R.drawable.ic_kids_clock_24,
                            labelScale = tabLabelScale,
                            selected = activeTab == ChildHomeTab.REQUESTS,
                            shape = controlShape,
                            modifier = Modifier.weight(1f),
                            onClick = { activeTab = ChildHomeTab.REQUESTS },
                        )
                        BottomTabButton(
                            label = copy.tabMessagesLabel,
                            iconRes = R.drawable.ic_kids_chat_24,
                            labelScale = tabLabelScale,
                            selected = activeTab == ChildHomeTab.MESSAGES,
                            shape = controlShape,
                            modifier = Modifier.weight(1f),
                            onClick = { activeTab = ChildHomeTab.MESSAGES },
                        )
                    }
                }
            }
        }
    }

    if (showTransparencyDialog) {
        AlertDialog(
            onDismissRequest = { showTransparencyDialog = false },
            containerColor = palette.card,
            titleContentColor = palette.ink,
            textContentColor = palette.ink,
            title = {
                Text(
                    text = copy.whatAdultsSeeTitle,
                    style = MaterialTheme.typography.titleMedium.copy(textDirection = TextDirection.Unspecified),
                )
            },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(spaces.sm)) {
                    Text(
                        text = copy.whatAdultsSeeSubtitle,
                        style = MaterialTheme.typography.bodySmall.copy(textDirection = TextDirection.Unspecified),
                        color = palette.muted,
                    )
                    copy.transparencyLines.forEach { line ->
                        Text(
                            text = line,
                            style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
                            color = palette.ink,
                        )
                    }
                    Spacer(modifier = Modifier.height(spaces.xs))
                    OutlinedButton(
                        onClick = {
                            showTransparencyDialog = false
                            onOpenDeviceSetup()
                        },
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp),
                        shape = controlShape,
                        border = BorderStroke(1.dp, palette.border),
                    ) {
                        Text(
                            text = copy.openDeviceSetupLabel,
                            style = MaterialTheme.typography.labelLarge.copy(textDirection = TextDirection.Unspecified),
                            color = palette.primary,
                            textAlign = TextAlign.Center,
                        )
                    }
                }
            },
            confirmButton = {
                TextButton(
                    onClick = { showTransparencyDialog = false },
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text(text = copy.dialogCloseLabel, color = palette.primary)
                }
            },
        )
    }

    if (showActivityDialog) {
        AlertDialog(
            onDismissRequest = { showActivityDialog = false },
            containerColor = palette.card,
            titleContentColor = palette.ink,
            textContentColor = palette.ink,
            title = {
                Text(
                    text = copy.myActivityTitle,
                    style = MaterialTheme.typography.titleMedium.copy(textDirection = TextDirection.Unspecified),
                )
            },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(spaces.sm)) {
                    Text(
                        text = copy.myActivitySubtitle,
                        style = MaterialTheme.typography.bodySmall.copy(textDirection = TextDirection.Unspecified),
                        color = palette.muted,
                    )
                    if (copy.activityItems.isEmpty()) {
                        Text(
                            text = copy.activityEmptyLine,
                            style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
                            color = palette.muted,
                        )
                    } else {
                        copy.activityItems.forEach { item -> ActivityRow(item, stacked = fontScale >= LARGE_TEXT_SCALE) }
                    }
                }
            },
            confirmButton = {
                TextButton(
                    onClick = { showActivityDialog = false },
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text(text = copy.dialogCloseLabel, color = palette.primary)
                }
            },
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TodayTabContent(
    copy: ChildHomeCopy,
    compact: Boolean,
    cardShape: RoundedCornerShape,
    controlShape: RoundedCornerShape,
    cardBorder: BorderStroke?,
    onCallParent: () -> Unit,
    onAskMoreTime: () -> Unit,
    onSeeAllMessages: () -> Unit,
    onOpenTransparency: () -> Unit,
    onOpenActivity: () -> Unit,
    onSendSos: () -> Unit,
    showSos: Boolean,
    onOpenParentSettings: () -> Unit = {},
    onFinishSetup: () -> Unit = {},
    onInstallUpdate: () -> Unit = {},
    onOpenChildNotice: () -> Unit,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val spaces = OsraTokens.spaces

    // Header: avatar + title + "Call a parent" button. The button moves to its own line when both don't fit.
    FlowRow(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalArrangement = Arrangement.spacedBy(spaces.sm),
    ) {
        HeaderIdentity(
            avatarInitial = copy.avatarInitial,
            title = copy.headerTitle,
            modifier = Modifier
                .align(Alignment.CenterVertically)
                .padding(end = spaces.sm),
        )
        CallParentPill(label = copy.callParentLabel, shape = controlShape, onClick = onCallParent)
    }

    // Wind-down warning state (when active).
    if (!copy.windDownBanner.isNullOrBlank()) {
        Surface(
            modifier = Modifier.fillMaxWidth(),
            shape = cardShape,
            color = palette.warnContainer,
            contentColor = palette.onWarnContainer,
        ) {
            Text(
                text = copy.windDownBanner,
                modifier = Modifier.padding(spaces.lg),
                style = MaterialTheme.typography.titleSmall.copy(textDirection = TextDirection.Unspecified),
            )
        }
    }

    // #1799: calm in-app "Update ready" card handing directly to the system installer.
    if (copy.updateReadyTitle.isNotEmpty() && copy.updateReadyButtonLabel.isNotEmpty()) {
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
                    text = copy.updateReadyTitle,
                    style = MaterialTheme.typography.titleMedium.copy(
                        fontWeight = FontWeight.SemiBold,
                        textDirection = TextDirection.Unspecified,
                    ),
                    color = palette.ink,
                )
                if (copy.updateReadyBody.isNotEmpty()) {
                    Text(
                        text = copy.updateReadyBody,
                        style = MaterialTheme.typography.bodyMedium.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.muted,
                    )
                }
                Button(
                    onClick = onInstallUpdate,
                    shape = controlShape,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = palette.primary,
                        contentColor = palette.onPrimary,
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = 48.dp),
                ) {
                    Text(text = copy.updateReadyButtonLabel)
                }
            }
        }
    }

    // #1647 Item A: compact row shown only when the last setup page was left unfinished or required grants are missing.
    if (copy.finishSetupTitle.isNotEmpty()) {
        Surface(
            modifier = Modifier.fillMaxWidth(),
            shape = cardShape,
            color = palette.card,
            border = cardBorder,
        ) {
            NavigationListRow(
                title = copy.finishSetupTitle,
                subtitle = copy.finishSetupSubtitle,
                actionLabel = copy.openLabel,
                onClick = onFinishSetup,
            )
        }
    }

    // Main screen-time ring card + one primary "Ask for more time" CTA.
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
            verticalArrangement = Arrangement.spacedBy(spaces.lg),
        ) {
            if (copy.hasDailyLimit) {
                // "How much time do I have?" is the first thing a child looks for, so the number is the biggest
                // thing on the page. TalkBack reads the full sentence once instead of a bare number.
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .semantics(mergeDescendants = true) {},
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(spaces.md),
                ) {
                    val showCaption = ringCaptionFits(copy.ringUnit)
                    TimeLeftRing(
                        fraction = copy.ringFraction,
                        number = copy.ringNumber,
                        unit = copy.ringUnit.takeIf { showCaption },
                        description = copy.timeLeftHeadline,
                        warning = !copy.windDownBanner.isNullOrBlank(),
                    )
                    // Without the caption in the ring, the sentence under it says what the number means.
                    if (!showCaption) {
                        Text(
                            text = copy.timeLeftHeadline,
                            modifier = Modifier.clearAndSetSemantics {},
                            style = MaterialTheme.typography.titleMedium.copy(textDirection = TextDirection.Unspecified),
                            color = palette.ink,
                            textAlign = TextAlign.Center,
                        )
                    }
                    Text(
                        text = copy.usedOfLimitLine,
                        style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
                        color = palette.muted,
                        textAlign = TextAlign.Center,
                    )
                }

                Button(
                    onClick = onAskMoreTime,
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
                        text = copy.askMoreTimeLabel,
                        style = MaterialTheme.typography.labelLarge.copy(textDirection = TextDirection.Unspecified),
                        textAlign = TextAlign.Center,
                    )
                }
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(spaces.xs)) {
                    Text(
                        text = copy.timeLeftHeadline,
                        style = MaterialTheme.typography.titleMedium.copy(textDirection = TextDirection.Unspecified),
                        color = palette.ink,
                    )
                    Text(
                        text = copy.usedOfLimitLine,
                        style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
                        color = palette.muted,
                    )
                }
            }
        }
    }

    // Next routine + Bedtime: two coloured signs, each a picture, a name and a time.
    val nextSign: @Composable (Modifier) -> Unit = { modifier ->
        ScheduleSign(
            iconRes = R.drawable.ic_kids_routine_24,
            label = copy.nextRoutineName ?: copy.nextLabel,
            value = copy.nextRoutineTime ?: copy.nextRoutineLine,
            valueIsTime = copy.nextRoutineTime != null,
            description = copy.nextRoutineLine,
            container = palette.bandSchool,
            shape = cardShape,
            modifier = modifier,
        )
    }
    if (copy.bedtimeValue.isNullOrBlank()) {
        nextSign(Modifier.fillMaxWidth())
    } else {
        val bedtimeSign: @Composable (Modifier) -> Unit = { modifier ->
            ScheduleSign(
                iconRes = R.drawable.ic_kids_bedtime_24,
                label = copy.bedtimeLabel,
                value = copy.bedtimeValue,
                valueIsTime = true,
                description = null,
                container = palette.bandBedtime,
                shape = cardShape,
                modifier = modifier,
            )
        }
        PairedTiles(compact = compact, first = nextSign, second = bedtimeSign)
    }

    // Pending request card (G10 — prevents duplicate requests; ages out after 2 h).
    if (!copy.pendingTitle.isNullOrBlank()) {
        PendingRequestCard(
            title = copy.pendingTitle,
            sentLine = copy.pendingSentLine.orEmpty(),
            badge = copy.pendingBadge.orEmpty(),
            isWaiting = copy.pendingIsWaiting,
            shape = cardShape,
        )
    }

    // Latest parent decision preview (G10 — no "note from parents" row; links to Messages).
    if (copy.latestDecision != null) {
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
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = copy.latestSectionLabel,
                        modifier = Modifier.weight(1f),
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        style = MaterialTheme.typography.labelMedium.copy(
                            fontWeight = FontWeight.SemiBold,
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.muted,
                    )
                    TextButton(
                        onClick = onSeeAllMessages,
                        modifier = Modifier.heightIn(min = 48.dp),
                    ) {
                        Text(text = copy.seeAllLabel, color = palette.primary, maxLines = 1, softWrap = false)
                    }
                }
                Text(
                    text = copy.latestDecision.title,
                    style = MaterialTheme.typography.titleMedium.copy(textDirection = TextDirection.Unspecified),
                    color = palette.ink,
                )
                Text(
                    text = copy.latestDecision.subtitle,
                    style = MaterialTheme.typography.bodySmall.copy(textDirection = TextDirection.Unspecified),
                    color = palette.muted,
                )
            }
        }
    }

    // "What {adults} can see" + "My activity": two picture tiles.
    PairedTiles(
        compact = compact,
        first = { modifier ->
            PictureTile(
                iconRes = R.drawable.ic_kids_visible_24,
                title = copy.whatAdultsSeeTitle,
                name = copy.sendSosName,
                shape = cardShape,
                border = cardBorder,
                modifier = modifier,
                onClick = onOpenTransparency,
            )
        },
        second = { modifier ->
            PictureTile(
                iconRes = R.drawable.ic_kids_activity_24,
                title = copy.myActivityTitle,
                shape = cardShape,
                border = cardBorder,
                modifier = modifier,
                onClick = onOpenActivity,
            )
        },
    )

    // #1374: one permanent way to open the child's notice again.
    NavigationListRow(
        title = copy.childNoticeTitle,
        subtitle = copy.childNoticeSubtitle,
        actionLabel = copy.openLabel,
        onClick = onOpenChildNotice,
    )

    if (showSos) SosRow(label = copy.sendSosLabel, shape = controlShape, onClick = onSendSos)

    // #1304 (Ahmed, 28 Nov): the parent needs a place to find "Remove protection". It is the last row on the page
    // because it is not for the child; it opens device setup, which asks for the parent PIN first.
    if (copy.parentSettingsTitle.isNotEmpty()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(controlShape)
                .clickable(role = Role.Button, onClick = onOpenParentSettings)
                .heightIn(min = 48.dp)
                .padding(horizontal = spaces.sm, vertical = spaces.sm),
            horizontalArrangement = Arrangement.spacedBy(spaces.sm),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            KidsIcon(R.drawable.ic_kids_settings_24, tint = palette.muted, size = 20.dp)
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = copy.parentSettingsTitle,
                    style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
                    color = palette.muted,
                )
                Text(
                    text = copy.parentSettingsSubtitle,
                    style = MaterialTheme.typography.bodySmall.copy(textDirection = TextDirection.Unspecified),
                    color = palette.muted,
                )
            }
            KidsIcon(R.drawable.ic_kids_chevron_24, tint = palette.muted, size = 20.dp)
        }
    }
}

/**
 * SOS above the tabs takes two lines, so the page keeps its room; more only where the words without the name need more.
 * Only the name is shortened, never "SOS".
 */
@Composable
private fun PinnedSosRow(label: String, name: String, shape: RoundedCornerShape, onClick: () -> Unit) {
    BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
        val style = sosLabelStyle()
        val density = LocalDensity.current
        val measurer = rememberTextMeasurer()
        val direction = LocalLayoutDirection.current
        val padding = ButtonDefaults.ContentPadding
        val room = maxWidth - padding.calculateLeftPadding(direction) - padding.calculateRightPadding(direction) -
            BUTTON_ICON_SIZE - OsraTokens.spaces.sm
        val shown = remember(label, name, room, density, style, measurer) {
            val limits = Constraints(maxWidth = with(density) { room.roundToPx() }.coerceAtLeast(0))
            ChildHomePolicy.sosLabelInFewestLines(label, name) {
                measurer.measure(AnnotatedString(it), style = style, constraints = limits).lineCount
            }
        }
        SosRow(label = shown, spokenLabel = label, shape = shape, onClick = onClick)
    }
}

@Composable
private fun sosLabelStyle() = MaterialTheme.typography.labelLarge.copy(textDirection = TextDirection.Unspecified)

/** Calm SOS row (Build Condition 5 / F5, Karim 26 Nov 10:27 — NEVER a red button). */
@Composable
private fun SosRow(label: String, shape: RoundedCornerShape, onClick: () -> Unit, spokenLabel: String = label) {
    val palette = OsraTheme.LocalOsraPalette.current
    OutlinedButton(
        onClick = onClick,
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp),
        shape = shape,
        border = BorderStroke(1.dp, palette.border),
        colors = ButtonDefaults.outlinedButtonColors(
            containerColor = palette.card,
            contentColor = palette.ink,
        ),
    ) {
        ButtonIcon(R.drawable.ic_kids_sos_help_24)
        Text(
            text = label,
            modifier = if (spokenLabel == label) Modifier else Modifier.semantics { contentDescription = spokenLabel },
            style = sosLabelStyle(),
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
private fun RequestsTabContent(
    copy: ChildHomeCopy,
    compact: Boolean,
    cardShape: RoundedCornerShape,
    controlShape: RoundedCornerShape,
    cardBorder: BorderStroke?,
    requestSendState: TimeRequestSendState,
    selectedMinutes: Int,
    onSelectMinutes: (Int) -> Unit,
    timeAnswer: ChildTimeAnswerUi?,
    answeredSentLine: String?,
    onRequestMoreTime: (Int) -> Unit,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val spaces = OsraTokens.spaces

    Text(
        text = copy.requestsHeaderTitle,
        style = MaterialTheme.typography.headlineSmall.copy(textDirection = TextDirection.Unspecified),
        color = palette.ink,
    )

    val waitingForTime = copy.pendingIsWaiting && copy.pendingTimeSentAtMs != null
    if (waitingForTime || timeAnswer != null) {
        RequestStepsCard(
            title = timeAnswer?.title ?: copy.pendingTitle.orEmpty(),
            line = timeAnswer?.line,
            sentLabel = if (timeAnswer != null) answeredSentLine else copy.pendingSentLine,
            waitingLabel = copy.requestWaitingLabel,
            answered = timeAnswer != null,
            answerLabel = timeAnswer?.amountLabel ?: copy.requestAnswerLabel,
            compact = compact,
            shape = cardShape,
            border = cardBorder,
        )
    } else if (!copy.pendingTitle.isNullOrBlank()) {
        PendingRequestCard(
            title = copy.pendingTitle,
            sentLine = copy.pendingSentLine.orEmpty(),
            badge = copy.pendingBadge.orEmpty(),
            isWaiting = copy.pendingIsWaiting,
            shape = cardShape,
        )
    }

    if (!copy.hasDailyLimit) {
        Surface(
            modifier = Modifier.fillMaxWidth(),
            shape = cardShape,
            color = palette.card,
            border = cardBorder,
        ) {
            Text(
                text = copy.requestsDisabledLine,
                modifier = Modifier.padding(spaces.lg),
                style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
                color = palette.muted,
            )
        }
        return
    }
    // One request at a time (G10): nothing to pick while a parent still has to answer.
    if (copy.pendingIsWaiting || copy.requestOptions.isEmpty()) return

    // #1577 (Karim 6 Dec): 15 min, 30 min, or 1 h of daily screen time (no per-app scope, no note).
    // Picking an amount sends nothing; only the one Send button does.
    val option = copy.requestOptions.firstOrNull { it.minutes == selectedMinutes } ?: copy.requestOptions.first()
    val sending = requestSendState == TimeRequestSendState.SENDING
    Text(
        text = copy.requestQuestionLabel,
        style = MaterialTheme.typography.labelMedium.copy(
            fontWeight = FontWeight.SemiBold,
            textDirection = TextDirection.Unspecified,
        ),
        color = palette.muted,
    )
    val tiles: @Composable (Modifier) -> Unit = { modifier ->
        copy.requestOptions.forEach { item ->
            DurationTile(
                option = item,
                selected = item.minutes == option.minutes,
                checkAboveText = !compact,
                shape = cardShape,
                modifier = modifier,
                onClick = { if (!sending) onSelectMinutes(item.minutes) },
            )
        }
    }
    if (compact) {
        Column(
            modifier = Modifier.fillMaxWidth().selectableGroup(),
            verticalArrangement = Arrangement.spacedBy(spaces.sm),
        ) { tiles(Modifier.fillMaxWidth()) }
    } else {
        Row(
            modifier = Modifier.fillMaxWidth().height(IntrinsicSize.Max).selectableGroup(),
            horizontalArrangement = Arrangement.spacedBy(spaces.sm),
        ) { tiles(Modifier.weight(1f).fillMaxHeight()) }
    }

    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = cardShape,
        color = palette.tint,
        border = cardBorder,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(spaces.lg),
            verticalArrangement = Arrangement.spacedBy(spaces.sm),
        ) {
            Text(
                text = copy.requestPreviewEyebrow,
                style = MaterialTheme.typography.labelMedium.copy(
                    fontWeight = FontWeight.SemiBold,
                    textDirection = TextDirection.Unspecified,
                ),
                color = palette.muted,
            )
            Text(
                text = option.previewSentence,
                style = MaterialTheme.typography.titleMedium.copy(textDirection = TextDirection.Unspecified),
                color = palette.ink,
            )
            Text(
                text = copy.requestsGoesToLine,
                style = MaterialTheme.typography.bodySmall.copy(textDirection = TextDirection.Unspecified),
                color = palette.muted,
            )
        }
    }

    if (requestSendState == TimeRequestSendState.FAILED && copy.requestFailedLine.isNotBlank()) {
        Text(
            text = copy.requestFailedLine,
            style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
            color = palette.warn,
        )
    }
    Button(
        onClick = { onRequestMoreTime(option.minutes) },
        enabled = !sending,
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
            text = if (sending) copy.requestSendingLabel else copy.requestSendLabel,
            style = MaterialTheme.typography.labelLarge.copy(textDirection = TextDirection.Unspecified),
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
private fun MessagesTabContent(
    copy: ChildHomeCopy,
    cardShape: RoundedCornerShape,
    cardBorder: BorderStroke?,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val spaces = OsraTokens.spaces

    Text(
        text = copy.messagesHeaderTitle,
        style = MaterialTheme.typography.headlineSmall.copy(textDirection = TextDirection.Unspecified),
        color = palette.ink,
    )

    if (copy.allDecisions.isEmpty()) {
        Surface(
            modifier = Modifier.fillMaxWidth(),
            shape = cardShape,
            color = palette.card,
            border = cardBorder,
        ) {
            Text(
                text = copy.messagesEmptyLine,
                modifier = Modifier.padding(spaces.lg),
                style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
                color = palette.muted,
            )
        }
    } else {
        copy.allDecisions.forEach { item ->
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
                    verticalArrangement = Arrangement.spacedBy(spaces.xs),
                ) {
                    Text(
                        text = item.title,
                        style = MaterialTheme.typography.titleMedium.copy(textDirection = TextDirection.Unspecified),
                        color = palette.ink,
                    )
                    Text(
                        text = item.subtitle,
                        style = MaterialTheme.typography.bodySmall.copy(textDirection = TextDirection.Unspecified),
                        color = palette.muted,
                    )
                    Surface(
                        shape = RoundedCornerShape(radii.control),
                        color = palette.tint,
                        contentColor = palette.ok,
                    ) {
                        Text(
                            text = item.badge,
                            modifier = Modifier.padding(horizontal = spaces.sm, vertical = spaces.xs),
                            style = MaterialTheme.typography.labelMedium.copy(
                                fontWeight = FontWeight.SemiBold,
                                textDirection = TextDirection.Unspecified,
                            ),
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun HeaderIdentity(avatarInitial: String, title: String, modifier: Modifier = Modifier) {
    val palette = OsraTheme.LocalOsraPalette.current
    val spaces = OsraTokens.spaces
    Row(
        modifier = modifier,
        horizontalArrangement = Arrangement.spacedBy(spaces.md),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier = Modifier
                .size(OsraTokens.sizes.avatar)
                .clip(CircleShape)
                .background(palette.primary),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = avatarInitial,
                // Sized in dp: the circle does not grow with the text, so a letter that did would be cut off.
                style = MaterialTheme.typography.titleMedium.copy(
                    fontSize = with(LocalDensity.current) { 17.dp.toSp() },
                    lineHeight = with(LocalDensity.current) { 22.dp.toSp() },
                    fontWeight = FontWeight.Bold,
                ),
                color = palette.onPrimary,
            )
        }
        Text(
            text = title,
            style = MaterialTheme.typography.headlineSmall.copy(textDirection = TextDirection.Unspecified),
            color = palette.ink,
        )
    }
}

@Composable
private fun CallParentPill(label: String, shape: RoundedCornerShape, onClick: () -> Unit) {
    val palette = OsraTheme.LocalOsraPalette.current
    OutlinedButton(
        onClick = onClick,
        modifier = Modifier.heightIn(min = 48.dp),
        shape = shape,
        contentPadding = PaddingValues(horizontal = OsraTokens.spaces.lg, vertical = OsraTokens.spaces.sm),
        border = BorderStroke(1.dp, palette.border),
        colors = ButtonDefaults.outlinedButtonColors(
            containerColor = palette.tint,
            contentColor = palette.primary,
        ),
    ) {
        ButtonIcon(R.drawable.ic_kids_phone_24)
        Text(
            text = label,
            style = MaterialTheme.typography.labelLarge.copy(textDirection = TextDirection.Unspecified),
        )
    }
}

/** Whether "min left" fits on one line inside the ring: the longest one, Arabic, does so only up to about 1.1x text. */
@Composable
private fun ringCaptionFits(unit: String): Boolean {
    val density = LocalDensity.current
    val style = ringCaptionStyle()
    val measurer = rememberTextMeasurer()
    val widthPx = remember(unit, density, style, measurer) {
        measurer.measure(AnnotatedString(unit), style = style, softWrap = false, maxLines = 1).size.width
    }
    return unit.isNotBlank() &&
        ChildHomePolicy.shouldShowRingCaption(density.fontScale) &&
        ChildHomePolicy.ringCaptionFits(widthPx / density.density)
}

@Composable
private fun ringCaptionStyle() = MaterialTheme.typography.titleSmall.copy(textDirection = TextDirection.Unspecified)

@Composable
private fun TimeLeftRing(
    fraction: Float,
    number: String,
    unit: String?,
    description: String,
    warning: Boolean,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val fontScale = LocalDensity.current.fontScale
    val trackColor = palette.track
    val activeColor = if (warning) palette.warn else palette.primary
    Box(
        modifier = Modifier
            .size(172.dp)
            .clearAndSetSemantics { contentDescription = description },
        contentAlignment = Alignment.Center,
    ) {
        Canvas(modifier = Modifier.fillMaxSize().padding(8.dp)) {
            val stroke = Stroke(width = 16.dp.toPx(), cap = StrokeCap.Round)
            drawArc(
                color = trackColor,
                startAngle = -90f,
                sweepAngle = 360f,
                useCenter = false,
                style = stroke,
            )
            drawArc(
                color = activeColor,
                startAngle = -90f,
                sweepAngle = 360f * fraction.coerceIn(0f, 1f),
                useCenter = false,
                style = stroke,
            )
        }
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(
                text = number,
                style = MaterialTheme.typography.displaySmall.copy(
                    fontSize = ChildHomePolicy.ringNumberSp(number, fontScale).sp,
                ),
                color = palette.ink,
                maxLines = 1,
                softWrap = false,
            )
            if (unit != null) {
                Text(
                    text = unit,
                    style = ringCaptionStyle(),
                    color = palette.muted,
                    maxLines = 1,
                )
            }
        }
    }
}

/** A decorative picture: the text beside it is what TalkBack reads. */
@Composable
private fun KidsIcon(iconRes: Int, tint: Color, size: Dp = 24.dp) {
    Icon(
        painter = painterResource(id = iconRes),
        contentDescription = null,
        tint = tint,
        modifier = Modifier.size(size),
    )
}

/** The picture in front of a button's words, in the button's own colour. */
@Composable
private fun ButtonIcon(iconRes: Int) {
    KidsIcon(iconRes, tint = LocalContentColor.current, size = BUTTON_ICON_SIZE)
    Spacer(modifier = Modifier.width(OsraTokens.spaces.sm))
}

/** Two tiles side by side at the same height, or one under the other on a narrow screen or with large text. */
@Composable
private fun PairedTiles(
    compact: Boolean,
    first: @Composable (Modifier) -> Unit,
    second: @Composable (Modifier) -> Unit,
) {
    val gap = Arrangement.spacedBy(OsraTokens.spaces.sm)
    if (compact) {
        Column(modifier = Modifier.fillMaxWidth(), verticalArrangement = gap) {
            first(Modifier.fillMaxWidth())
            second(Modifier.fillMaxWidth())
        }
    } else {
        Row(modifier = Modifier.fillMaxWidth().height(IntrinsicSize.Max), horizontalArrangement = gap) {
            first(Modifier.weight(1f).fillMaxHeight())
            second(Modifier.weight(1f).fillMaxHeight())
        }
    }
}

@Composable
private fun ScheduleSign(
    iconRes: Int,
    label: String,
    value: String,
    valueIsTime: Boolean,
    description: String?,
    container: Color,
    shape: RoundedCornerShape,
    modifier: Modifier,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val spaces = OsraTokens.spaces
    Surface(
        modifier = if (description == null) {
            modifier.semantics(mergeDescendants = true) {}
        } else {
            modifier.clearAndSetSemantics { contentDescription = description }
        },
        shape = shape,
        color = container,
        contentColor = palette.bandInk,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = spaces.md, vertical = spaces.md),
            horizontalArrangement = Arrangement.spacedBy(spaces.md),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            KidsIcon(iconRes, tint = palette.bandInk)
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = label,
                    style = MaterialTheme.typography.bodySmall.copy(textDirection = TextDirection.Unspecified),
                )
                Text(
                    text = value,
                    style = (if (valueIsTime) MaterialTheme.typography.titleLarge else MaterialTheme.typography.titleSmall)
                        .copy(textDirection = TextDirection.Unspecified),
                )
            }
        }
    }
}

@Composable
private fun PictureTile(
    iconRes: Int,
    title: String,
    shape: RoundedCornerShape,
    border: BorderStroke?,
    modifier: Modifier,
    onClick: () -> Unit,
    name: String = "",
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val spaces = OsraTokens.spaces
    val style = MaterialTheme.typography.titleSmall.copy(textDirection = TextDirection.Unspecified)
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    // The two tiles share one height, so a tile can't ask for its width while it is composed; it learns it here.
    var room by remember { mutableIntStateOf(0) }
    val shown = remember(title, name, room, density, style, measurer) {
        if (room == 0) title else ChildHomePolicy.tileTitleThatFits(title, name) { text ->
            val lines = measurer.measure(AnnotatedString(text), style = style, constraints = Constraints(maxWidth = room))
            List(lines.lineCount) { lines.getLineEnd(it) }
        }
    }
    Surface(
        modifier = modifier
            .clip(shape)
            .clickable(role = Role.Button, onClick = onClick),
        shape = shape,
        color = palette.card,
        border = border,
    ) {
        Column(
            modifier = Modifier.padding(spaces.md),
            verticalArrangement = Arrangement.spacedBy(spaces.sm),
        ) {
            Box(
                modifier = Modifier
                    .size(OsraTokens.sizes.avatar)
                    .clip(RoundedCornerShape(radii.control))
                    .background(palette.tint),
                contentAlignment = Alignment.Center,
            ) {
                KidsIcon(iconRes, tint = palette.primary)
            }
            Text(
                text = shown,
                modifier = Modifier
                    .fillMaxWidth()
                    .onSizeChanged { room = it.width }
                    .semantics { if (shown != title) contentDescription = title },
                style = style,
                color = palette.ink,
            )
        }
    }
}

/** An app and its time. With large text the time goes below, or it leaves too little width for "YouTube". */
@Composable
private fun ActivityRow(item: ChildActivityItemUi, stacked: Boolean) {
    val palette = OsraTheme.LocalOsraPalette.current
    val name: @Composable (Modifier) -> Unit = { modifier ->
        Text(
            text = item.appName,
            modifier = modifier,
            style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
            color = palette.ink,
        )
    }
    val time: @Composable () -> Unit = {
        Text(
            text = item.durationText,
            style = MaterialTheme.typography.bodySmall.copy(textDirection = TextDirection.Unspecified),
            color = palette.muted,
        )
    }
    // TalkBack reads an app together with its time.
    val together = Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}
    if (stacked) {
        Column(modifier = together) {
            name(Modifier.fillMaxWidth())
            time()
        }
    } else {
        Row(
            modifier = together,
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            name(Modifier.weight(1f).padding(end = OsraTokens.spaces.sm))
            time()
        }
    }
}

/** Sent, waiting, answer: where the child's request is now. */
@Composable
private fun RequestStepsCard(
    title: String,
    line: String?,
    sentLabel: String?,
    waitingLabel: String,
    answered: Boolean,
    answerLabel: String?,
    compact: Boolean,
    shape: RoundedCornerShape,
    border: BorderStroke?,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val spaces = OsraTokens.spaces
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = shape,
        color = palette.card,
        border = border,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(spaces.lg),
            verticalArrangement = Arrangement.spacedBy(spaces.lg),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleMedium.copy(textDirection = TextDirection.Unspecified),
                color = palette.ink,
                textAlign = TextAlign.Center,
            )
            val steps: @Composable (Modifier) -> Unit = { modifier ->
                RequestStep(R.drawable.ic_kids_send_24, sentLabel, reached = true, compact, modifier)
                RequestStep(R.drawable.ic_kids_clock_24, waitingLabel, reached = true, compact, modifier)
                RequestStep(R.drawable.ic_check_24, answerLabel, reached = answered, compact, modifier)
            }
            if (compact) {
                Column(modifier = Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(spaces.md)) {
                    steps(Modifier.fillMaxWidth())
                }
            } else {
                Row(modifier = Modifier.fillMaxWidth()) { steps(Modifier.weight(1f)) }
            }
            if (!line.isNullOrBlank()) {
                Text(
                    text = line,
                    style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
                    color = palette.muted,
                    textAlign = TextAlign.Center,
                )
            }
        }
    }
}

@Composable
private fun RequestStep(iconRes: Int, label: String?, reached: Boolean, compact: Boolean, modifier: Modifier) {
    val palette = OsraTheme.LocalOsraPalette.current
    val spaces = OsraTokens.spaces
    val dot: @Composable () -> Unit = {
        Box(
            modifier = Modifier
                .size(OsraTokens.sizes.avatar)
                .clip(CircleShape)
                .background(if (reached) palette.primary else palette.track),
            contentAlignment = Alignment.Center,
        ) {
            KidsIcon(iconRes, tint = if (reached) palette.onPrimary else palette.muted, size = 20.dp)
        }
    }
    val words: @Composable () -> Unit = {
        if (!label.isNullOrBlank()) {
            Text(
                text = label,
                style = MaterialTheme.typography.bodySmall.copy(textDirection = TextDirection.Unspecified),
                color = if (reached) palette.ink else palette.muted,
                textAlign = if (compact) TextAlign.Start else TextAlign.Center,
            )
        }
    }
    if (compact) {
        Row(
            modifier = modifier,
            horizontalArrangement = Arrangement.spacedBy(spaces.md),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            dot()
            words()
        }
    } else {
        Column(
            modifier = modifier.padding(horizontal = spaces.xs),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(spaces.sm),
        ) {
            dot()
            words()
        }
    }
}

@Composable
private fun PendingRequestCard(
    title: String,
    sentLine: String,
    badge: String,
    isWaiting: Boolean,
    shape: RoundedCornerShape,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val spaces = OsraTokens.spaces
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = shape,
        color = if (isWaiting) palette.warnContainer else palette.card,
        contentColor = if (isWaiting) palette.onWarnContainer else palette.ink,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(spaces.lg),
            verticalArrangement = Arrangement.spacedBy(spaces.xs),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleSmall.copy(textDirection = TextDirection.Unspecified),
            )
            if (sentLine.isNotBlank()) {
                Text(
                    text = sentLine,
                    style = MaterialTheme.typography.bodySmall.copy(textDirection = TextDirection.Unspecified),
                    color = if (isWaiting) palette.onWarnContainer else palette.muted,
                )
            }
            if (badge.isNotBlank()) {
                Surface(
                    shape = RoundedCornerShape(radii.control),
                    color = palette.card,
                    contentColor = if (isWaiting) palette.warn else palette.muted,
                ) {
                    Text(
                        text = badge,
                        modifier = Modifier.padding(horizontal = spaces.sm, vertical = spaces.xs),
                        style = MaterialTheme.typography.labelMedium.copy(
                            fontWeight = FontWeight.SemiBold,
                            textDirection = TextDirection.Unspecified,
                        ),
                    )
                }
            }
        }
    }
}

@Composable
private fun NavigationListRow(
    title: String,
    subtitle: String,
    actionLabel: String,
    onClick: () -> Unit,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val spaces = OsraTokens.spaces
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 56.dp)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = spaces.lg, vertical = spaces.md),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .padding(end = spaces.md),
            verticalArrangement = Arrangement.spacedBy(spaces.xxs),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleSmall.copy(textDirection = TextDirection.Unspecified),
                color = palette.ink,
            )
            Text(
                text = subtitle,
                style = MaterialTheme.typography.bodySmall.copy(textDirection = TextDirection.Unspecified),
                color = palette.muted,
            )
        }
        Text(
            text = actionLabel,
            style = MaterialTheme.typography.labelLarge.copy(textDirection = TextDirection.Unspecified),
            color = palette.primary,
        )
    }
}

/** One text size for all tabs, so that the longest word stays whole on its line. See [ChildHomePolicy.tabLabelScale]. */
@Composable
private fun rememberTabLabelScale(labels: List<String>, barWidth: Int): Float {
    val density = LocalDensity.current
    val measurer = rememberTextMeasurer()
    val style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.Bold)
    return remember(labels, barWidth, density, measurer, style) {
        val spaces = OsraTokens.spaces
        val room = with(density) { ((barWidth.toDp() - spaces.sm * 2) / labels.size - spaces.xs * 4).toPx() }
        ChildHomePolicy.tabLabelScale(density.fontScale) { scale ->
            val sized = style.copy(fontSize = style.fontSize * (scale / density.fontScale))
            // Before the bar has its width there is nothing to compare with.
            barWidth == 0 || labels.all { measurer.measure(AnnotatedString(it), style = sized, softWrap = false).size.width <= room }
        }
    }
}

@Composable
private fun BottomTabButton(
    label: String,
    iconRes: Int,
    labelScale: Float,
    selected: Boolean,
    shape: RoundedCornerShape,
    modifier: Modifier,
    onClick: () -> Unit,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val spaces = OsraTokens.spaces
    val labelStyle = MaterialTheme.typography.labelMedium
    // The scale already holds the phone's text size, so it is taken out of the sp here.
    val ownScale = labelScale / LocalDensity.current.fontScale
    Surface(
        modifier = modifier
            .heightIn(min = 48.dp)
            .padding(horizontal = spaces.xs)
            .clip(shape)
            .selectable(selected = selected, role = Role.Tab, onClick = onClick),
        shape = shape,
        color = if (selected) palette.tint else OsraTheme.Transparent,
        contentColor = if (selected) palette.primary else palette.muted,
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(horizontal = spaces.xs, vertical = spaces.xs),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(spaces.xxs),
        ) {
            KidsIcon(iconRes, tint = LocalContentColor.current, size = 22.dp)
            Text(
                text = label,
                style = labelStyle.copy(
                    fontSize = labelStyle.fontSize * ownScale,
                    lineHeight = labelStyle.lineHeight * ownScale,
                    fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
                    textDirection = TextDirection.Unspecified,
                ),
                textAlign = TextAlign.Center,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}
