package com.familyshield.agent.enforcement

import com.familyshield.agent.R
import com.familyshield.agent.data.WindowKind
import com.familyshield.agent.data.WindowReason

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.net.VpnService
import android.os.Bundle
import android.util.Log
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.setContent
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.dp
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.DeviceUnlinker
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.network.dto.ParentCallContactDto
import com.familyshield.agent.setup.DisclosureActivity
import com.familyshield.agent.setup.DisclosureTopic
import com.familyshield.agent.sos.SosActivity
import com.familyshield.agent.ui.block.BlockedAppCopy
import com.familyshield.agent.ui.brand.OsraBrandBlock
import com.familyshield.agent.ui.brand.OsraEmergencyNoteBox
import com.familyshield.agent.ui.brand.OsraSloganFooter
import com.familyshield.agent.ui.brand.OsraStateBadge
import com.familyshield.agent.ui.callparent.CallParentChooser
import com.familyshield.agent.ui.callparent.CallParentDecision
import com.familyshield.agent.ui.callparent.CallParentNoNumberDialog
import com.familyshield.agent.ui.callparent.CallParentPolicy
import com.familyshield.agent.ui.block.BlockedAppScreen
import com.familyshield.agent.ui.block.StillOpenAppUi
import com.familyshield.agent.ui.request.AskParentActivity
import com.familyshield.agent.ui.theme.ChildUxFlags
import com.familyshield.agent.ui.theme.OsraTheme
import com.familyshield.agent.ui.theme.OsraTokens
import com.familyshield.agent.vpn.FilterVpnService
import com.familyshield.agent.vpn.VpnState
import java.time.ZonedDateTime
import java.util.UUID
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Full-screen overlay shown when the parent blocks an app or its daily limit is reached.
 * "Request access" POSTs an app_blocked alert to /v1/alerts/internal (HMAC-signed).
 * Cannot be dismissed to reveal the blocked app (AND-04): Back and "Exit to Home screen"
 * navigate directly to the home launcher and clear the app debounce.
 *
 * Issue #671: it is also the root of a task of its own (`AndroidManifest.xml`), so closing it returns to
 * what was underneath rather than to another agent screen, and it takes itself down on resume or stop
 * once the rules no longer block its app ([closeIfNoLongerBlocked]).
 */
@AndroidEntryPoint
class BlockActivity : ComponentActivity() {

    @Inject lateinit var api: ApiService
    @Inject lateinit var settings: AgentSettings
    @Inject lateinit var appBlocker: AppBlocker
    @Inject lateinit var rules: RuleRepository
    // S1 (osra-security#39): the same pause the filter service honours. Without it a blocked app tapped
    // while consent is withdrawn still increments the persisted counter and posts a row.
    @Inject lateinit var consent: com.familyshield.agent.data.ConsentState

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    // Issue #217: `launchMode="singleTask"` reuses this instance, so the package cannot be read once in
    // onCreate. These are Compose state, replaced by onNewIntent through [session]; the screen, the
    // label and both actions then follow the block that is actually in front.
    private var request by mutableStateOf(BlockRequest())

    /** #2133: this block came before the first rules; it is reported once they are here and block the app too. */
    private var reportWhenRulesArrive = false
    private var appLabel by mutableStateOf("")
    private var callParentChoices by mutableStateOf<List<ParentCallContactDto>>(emptyList())
    private var showNoParentNumberDialog by mutableStateOf(false)
    // #1295: live rules/decision state so C-02 clears "Waiting for a reply" when the parent allows
    // or explicitly keeps the app blocked while this screen stays open.
    private var rulesRevision by mutableStateOf(0)
    private val requestTracker = BlockRequestSendTracker()
    private var accessRequestState by mutableStateOf(AccessRequestUiState.IDLE)
    private val session = BlockSession(
        labelOf = { pkg -> applicationLabel(pkg) },
        onChanged = { newRequest, newLabel ->
            if (request.packageId != newRequest.packageId || request.reason != newRequest.reason) {
                requestTracker.onBlockChanged()
                accessRequestState = requestTracker.state
            }
            request = newRequest
            appLabel = newLabel
        },
    )

    private val vpnConsent = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        VpnState.endOwnConsent()
        if (result.resultCode == RESULT_OK && VpnState.isFilterLost(this, settings, consent)) {
            FilterVpnService.start(this)
        }
    }

    /** ADR-0021 decision 6 (#442): Reconnect shows the web filter disclosure first; only Agree reconnects. */
    private val disclosure = registerForActivityResult(DisclosureActivity.Contract()) { agreed ->
        if (agreed == DisclosureTopic.WEB_FILTER) reconnectFilter()
    }

    private fun reconnectFilter() {
        if (!VpnState.isFilterLost(this, settings, consent)) {
            finish()
            return
        }
        val prompt = VpnService.prepare(this)
        if (prompt == null) {
            FilterVpnService.start(this)
        } else {
            VpnState.beginOwnConsent()
            runCatching { vpnConsent.launch(prompt) }.onFailure { VpnState.endOwnConsent() }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        @Suppress("DEPRECATION")
        // Issue #87: same rule as the lock overlay - never over the keyguard. A block screen that covers
        // the bouncer hides the owner's PIN pad, and the blocked app is not in use while the phone is
        // locked anyway. turnScreenOn stays so a time-limit screen still wakes a dimmed device.
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
        WindowCompat.setDecorFitsSystemWindows(window, false)

        val keyguardLocked = getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked == true
        if (KeyguardPolicy.shouldDeferToKeyguard("blocked", keyguardLocked)) {
            traceClosing("create, phone locked")
            finish()
            return
        }

        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                goHome()
            }
        })

        applyIntent(intent)
        // Recheck before recording or reporting an attempt: a self-finishing relaunch for an app
        // that is no longer blocked must not increment AttemptCounter or page the parent.
        when (evaluateLaunchAction()) {
            BlockRecheckPolicy.LaunchAction.FINISH_SILENTLY -> {
                traceClosing("create")
                finish()
                return
            }
            BlockRecheckPolicy.LaunchAction.KEEP_AND_REPORT ->
                // #830: every confirmed block the child meets is reported, not only the "Request access"
                // tap, so the parent sees "tried to open X" with a growing attempt count.
                reportBlockedAttempt(request.packageId, request.reason)
            BlockRecheckPolicy.LaunchAction.KEEP_UNTIL_FIRST_RULES -> reportWhenRulesArrive = true
            BlockRecheckPolicy.LaunchAction.KEEP_WITHOUT_REPORT -> Unit
        }

        setContent {
            val useC02 = request.reason != REASON_FILTER_LOST && ChildUxFlags.c02BlockedScreenEnabled
            val darkTheme = isSystemInDarkTheme()
            SideEffect {
                val controller = WindowCompat.getInsetsController(window, window.decorView)
                val lightIconsBackground = !darkTheme
                controller.isAppearanceLightStatusBars = lightIconsBackground
                controller.isAppearanceLightNavigationBars = lightIconsBackground
            }
            if (useC02) {
                OsraTheme.OsraTheme(darkTheme = darkTheme) {
                    key(request.packageId, request.reason) {
                        @Suppress("UNUSED_VARIABLE")
                        val liveTick = rulesRevision
                        val explanation = BlockExplainPolicy.explain(
                            ruleSet = rules.cachedRules(),
                            packageId = request.packageId,
                            now = ZonedDateTime.now(),
                            minutesUsedToday = rules.minutesSnapshot(),
                            blocklist = rules.blocklistSnapshot(),
                            pausedInternet = rules.isInternetPaused(),
                            bonusMinutes = rules.bonusMinutesTodaySnapshot(),
                            declaresVpnService = rules.declaresVpnServiceSnapshot(request.packageId),
                            fallbackReason = request.reason,
                            fallbackWindow = request.window,
                            totalMinutesOverride = rules.totalMinutesUsedToday(),
                        )
                        val copy = buildC02Copy(appLabel, explanation)
                        BlockedAppScreen(
                            copy = copy,
                            opensExternalAskScreen = explanation.canAskForMoreTime,
                            requestState = accessRequestState,
                            onPrimaryRequest = {
                                if (explanation.canAskForMoreTime) {
                                    openAskParent()
                                } else {
                                    sendChildRequest(session.requestAccessPackage(), explanation, request.reason)
                                }
                            },
                            onOpenAllowedApp = { pkg -> openStillOpenTarget(pkg) },
                            onCallParent = ::openParentDialer,
                            onSendSos = { openSos() },
                            onExitHome = { goHome() },
                        )
                    }
                    if (callParentChoices.isNotEmpty()) {
                        CallParentChooser(
                            title = stringResource(R.string.c02_call_parent),
                            closeLabel = stringResource(R.string.c02_rules_close),
                            contacts = callParentChoices,
                            onDismiss = { callParentChoices = emptyList() },
                            onContactSelected = { contact ->
                                callParentChoices = emptyList()
                                openDialer(contact.phoneE164)
                            },
                        )
                    }
                    if (showNoParentNumberDialog) {
                        CallParentNoNumberDialog(
                            title = stringResource(R.string.call_parent_no_number_title),
                            body = stringResource(R.string.call_parent_no_number_body),
                            closeLabel = stringResource(R.string.c02_rules_close),
                            onDismiss = { showNoParentNumberDialog = false },
                        )
                    }
                }
            } else {
                OsraTheme.OsraTheme(darkTheme = darkTheme) {
                    val palette = OsraTheme.LocalOsraPalette.current
                    Surface(
                        modifier = Modifier.fillMaxSize(),
                        color = palette.page,
                        contentColor = palette.ink,
                    ) {
                        // Keyed on the package so the "Request sent" state belongs to one app, not to the
                        // instance: a second block starts with a fresh button.
                        key(request.packageId, request.reason) {
                            if (request.reason == REASON_FILTER_LOST) {
                                FilterRecoveryScreen(onReconnect = { disclosure.launch(DisclosureTopic.WEB_FILTER) }, onExit = ::goHome)
                            } else BlockScreen(
                                appLabel = appLabel,
                                timeLimit = request.timeLimit,
                                window = request.window,
                                requestState = accessRequestState,
                                onRequestAccess = { requestAccess(session.requestAccessPackage(), request.reason) },
                                onExit = { goHome() },
                            )
                        }
                    }
                }
            }
        }
    }

    /**
     * Issue #488: a block screen left open across an unlink kept saying the app was blocked, on a phone no
     * family manages any more. Two paths, the #479 shape:
     * - **while the screen is started** this receiver fires on [DeviceUnlinker.ACTION_UNLINKED];
     * - **on return from the background** [onResume] finds the phone unpaired, because the receiver is
     *   unregistered in `onStop` and would have missed the broadcast.
     */
    private val unlinkedReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                DeviceUnlinker.ACTION_UNLINKED -> if (!settings.isManagedWhenAlreadyActiveSync()) finish()
                VpnState.ACTION_FILTER_LOSS_CHANGED ->
                    if (request.reason == REASON_FILTER_LOST) closeIfNoLongerBlocked()
            }
        }
    }

    /**
     * #1295: live listener subscribed while C-02 is visible so a parent Allow closes this screen
     * without a trip through Home, and an explicit Keep blocked decision replaces "Waiting for a
     * reply". Runs on the UI thread against `session.request.packageId` (covering `singleTask` reuse).
     */
    private val rulesChangedListener: () -> Unit = {
        runOnUiThread {
            if (!isFinishing && !isDestroyed) {
                closeIfNoLongerBlocked()
                if (!isFinishing && !isDestroyed) {
                    refreshAccessRequestDecision()
                    rulesRevision += 1
                }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        rules.addRulesChangedListener(rulesChangedListener)
        ContextCompat.registerReceiver(
            this,
            unlinkedReceiver,
            IntentFilter(DeviceUnlinker.ACTION_UNLINKED).apply { addAction(VpnState.ACTION_FILTER_LOSS_CHANGED) },
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
    }

    override fun onStop() {
        rules.removeRulesChangedListener(rulesChangedListener)
        runCatching { unregisterReceiver(unlinkedReceiver) }
        // Issue #671: a screen the child left with Home must not lie in wait behind the next agent
        // screen. If the block has been lifted by now, it goes here rather than when it is uncovered.
        closeIfNoLongerBlocked()
        super.onStop()
    }

    override fun onPause() {
        super.onPause()
        BlockScreenExit.inFront = false
    }

    override fun onResume() {
        super.onResume()
        BlockScreenExit.inFront = true
        // Issue #488: the unlink happened while this screen was in the background.
        if (!settings.isManagedWhenAlreadyActiveSync()) finish()
        // Issue #671: the screen may be coming back from the ring, or from the keyguard. If the rules no
        // longer block its app, it must come down now — not show a block that was lifted minutes ago.
        closeIfNoLongerBlocked()
        if (!isFinishing && !isDestroyed) {
            refreshAccessRequestDecision()
            rulesRevision += 1
        }
    }

    /**
     * Issue #671 (Flip4 scenario run 1, #665): this screen used to stay up until the child chose "Exit to
     * Home screen", so one left with Home was uncovered by whatever agent screen closed next — the ring
     * at 19:10Z, or the bouncer after an unlock — while nothing was blocked any more.
     *
     * The question is the one that raised the screen: [RuleRepository.verdict] for the package on
     * screen, so an unknown rule set (paired, nothing cached) and a snapshot that has not caught up both
     * answer BLOCK and the screen **stays**. [BlockRecheckPolicy] holds that table and the reason each
     * row is safe; a re-check failing open would unblock an app the parent blocked, which is worse than
     * the bug this closes.
     */
    private fun closeIfNoLongerBlocked() {
        if (request.reason == REASON_FILTER_LOST) {
            if (!VpnState.isFilterLost(this, settings, consent)) finish()
            return
        }
        val pkg = session.request.packageId
        val decision = rules.verdict(pkg).decision
        if (BlockRecheckPolicy.decide(pkg, decision) == BlockRecheckPolicy.Action.FINISH) {
            traceClosing("recheck")
            finish()
        } else if (reportWhenRulesArrive && !rules.noRulesYet()) {
            reportWhenRulesArrive = false
            reportBlockedAttempt(pkg, session.request.reason)
        }
    }

    /** osra-security#186: a block screen that closes by itself says why. No app name, no rule. */
    private fun traceClosing(at: String) {
        Log.i(
            "OsraBlockTrace",
            "block screen closes at $at: paired=${settings.isManagedWhenAlreadyActiveSync()} paused=${consent.isPaused()} " +
                "reason=${request.reason} rules=${rules.cachedRules()?.rulesVersion} decision=${rules.verdict(request.packageId).decision}",
        )
    }

    private fun refreshAccessRequestDecision() {
        val nextState = RequestReplyPolicy.resolveAccessRequestState(
            currentState = requestTracker.state,
            activePackageId = session.request.packageId,
            activeRequestId = requestTracker.activeRequestId,
            requestSentAtMs = requestTracker.activeRequestSentAtMs,
            decisions = rules.cachedRules()?.recentRequestDecisions.orEmpty(),
        )
        if (requestTracker.onDecisionResolved(nextState)) {
            accessRequestState = requestTracker.state
        }
    }

    private fun evaluateLaunchAction(): BlockRecheckPolicy.LaunchAction {
        val isFilterRecovery = request.reason == REASON_FILTER_LOST
        val pkg = session.request.packageId
        val paired = settings.isManagedWhenAlreadyActiveSync()
        val consentPaused = consent.isPaused()
        val filterLost = isFilterRecovery && VpnState.isFilterLost(this, settings, consent)
        val decision = if (isFilterRecovery || !paired || consentPaused) {
            RuleRepository.Decision.ALLOW
        } else {
            rules.verdict(pkg).decision
        }
        return BlockRecheckPolicy.onLaunch(
            packageId = pkg,
            isFilterRecovery = isFilterRecovery,
            paired = paired,
            consentPaused = consentPaused,
            filterLost = filterLost,
            decision = decision,
            noRulesYet = rules.noRulesYet(),
        )
    }

    /**
     * Issue #217: a second block reuses this `singleTask` instance. Without this override the screen kept
     * the first app's package, so "Request access" asked the parent to unblock the wrong app.
     */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        reportWhenRulesArrive = false
        applyIntent(intent)
        // Hydrogen's #836 blocker: a `singleTask` reuse skipped the attempt report, which runs only in
        // onCreate — so a second block of the same or another app never incremented the parent's row.
        // Recheck first so a stale/self-finishing relaunch never emits a false attempt report.
        when (evaluateLaunchAction()) {
            BlockRecheckPolicy.LaunchAction.FINISH_SILENTLY -> {
                traceClosing("new intent")
                finish()
            }
            BlockRecheckPolicy.LaunchAction.KEEP_AND_REPORT ->
                reportBlockedAttempt(request.packageId, request.reason)
            BlockRecheckPolicy.LaunchAction.KEEP_UNTIL_FIRST_RULES -> reportWhenRulesArrive = true
            BlockRecheckPolicy.LaunchAction.KEEP_WITHOUT_REPORT -> Unit
        }
    }

    private fun applyIntent(intent: Intent) {
        session.apply(
            intent.getStringExtra(EXTRA_PACKAGE),
            intent.getStringExtra(EXTRA_REASON),
            windowFrom(intent),
        )
    }

    /** The app's user-facing name, or null when the OS cannot resolve it (the package id is then shown). */
    private fun applicationLabel(pkg: String): String? = runCatching {
        packageManager.getApplicationLabel(packageManager.getApplicationInfo(pkg, 0)).toString()
    }.getOrNull()

    private fun goHome() {
        // #741 AB01/AB05: the child chose to leave, so the service must not raise this screen again.
        BlockScreenExit.leftAtMs = android.os.SystemClock.elapsedRealtime()
        session.clearDebouncePackage()?.let { pkg ->
            runCatching { appBlocker.clearDebounce(pkg) }
        }
        val homeIntent = Intent(Intent.ACTION_MAIN).apply {
            addCategory(Intent.CATEGORY_HOME)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK
        }
        startActivity(homeIntent)
        finish()
    }

    /**
     * #830: one grouped `app_blocked` row per app per UTC day. The count is monotonic
     * ([AttemptCounter]); the server updates the existing row only when the count is higher and never
     * pushes again, so a child tapping a blocked app ten times reads "10 attempts" and one notification.
     */
    private fun reportBlockedAttempt(pkg: String, reason: String) {
        // Recovery has one incident alert from the VPN service, independent of app attempts.
        // Issue #1174 / Ahmed acceptance (7200575366): no app_blocked alert before initial setup completes.
        if (reason == REASON_FILTER_LOST || consent.isPaused()) return
        if (settings.isManagedWhenAlreadyActiveSync()) {
            val deviceId = settings.deviceIdSync()
            com.familyshield.agent.setup.SetupCompletionStore.seedUpgradeLatchIfNeeded(this, deviceId)
            if (!com.familyshield.agent.setup.SetupCompletionStore.isCompletedForDevice(this, deviceId)) return
        }
        if (!settings.isSignAndUploadAllowedSync()) return
        // #741 AB01/AB05: a repeated raise is the same attempt.
        if (!attemptOnce.firstTime(intent.getStringExtra(EXTRA_RAISE_ID))) return
        val day = java.time.LocalDate.now(java.time.ZoneOffset.UTC).toString()
        val attempts = AttemptCounter.next(this, "app", pkg, day)
        val appLabelSnapshot = appLabel
        scope.launch {
            if (!settings.isSignAndUploadAllowed()) return@launch
            runCatching {
                api.postInternalAlert(
                    AlertDto(
                        childId = settings.childId(),
                        deviceId = settings.deviceId(),
                        severity = "info",
                        category = "app_blocked",
                        title = "Blocked app opened",
                        body = "Your child tried to open a blocked app.",
                        metadata = mapOf("packageId" to pkg, "reason" to reason, "appName" to appLabelSnapshot),
                        dedupeKey = AlertKeys.blockedApp(pkg, day),
                        attemptCount = attempts,
                    ),
                )
            }
        }
    }

    /** POSTs an app_blocked alert for the blocked package; shows the existing failure sentence if it cannot be sent (no queue) and reuses the request UUID on retry. */
    private fun requestAccess(pkg: String, reason: String) {
        val attempt = requestTracker.beginAccessSend(
            enrollmentKey = settings.durableEnrollmentKeySync(),
            packageId = pkg,
        ) { UUID.randomUUID().toString() } ?: return
        val token = attempt.token
        val requestId = attempt.requestId
        val appLabelSnapshot = appLabel
        accessRequestState = requestTracker.state
        scope.launch {
            val sent = runCatching {
                if (!settings.isSignAndUploadAllowed() || consent.isPaused()) {
                    error("request_upload_unavailable")
                }
                api.postInternalAlert(
                    AlertDto(
                        childId = settings.childId(),
                        deviceId = settings.deviceId(),
                        severity = "info",
                        category = "app_blocked",
                        title = "Access requested",
                        body = BlockExplainPolicy.accessRequestBody(appLabelSnapshot, pkg),
                        metadata = mapOf(
                            "packageId" to pkg,
                            "reason" to reason,
                            "appName" to appLabelSnapshot,
                            "requestType" to "access",
                            "requestId" to requestId,
                        ),
                    ),
                )
            }.isSuccess
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                val updated = if (sent) {
                    requestTracker.onSendSuccess(token, requestId, System.currentTimeMillis())
                } else {
                    requestTracker.onSendFailure(token)
                }
                if (updated) {
                    accessRequestState = requestTracker.state
                    if (sent) {
                        refreshAccessRequestDecision()
                    }
                }
            }
        }
    }

    /** C-02 (#1179, G2/G3, #1116): posts either a daily-limit time request (`requestType = "time"`) or an app access request (`requestType = "access"`), carrying the snapshotted `appName`. Enters WAITING only on HTTP success; otherwise enters FAILED with no queue and reuses the pending access request UUID on retry. */
    private fun sendChildRequest(pkg: String, explanation: BlockExplanation, fallbackReason: String) {
        val appLabelSnapshot = appLabel
        val payload = BlockExplainPolicy.buildRequestPayload(
            packageId = pkg,
            explanation = explanation,
            fallbackReason = fallbackReason,
            requestedMinutes = 15,
            appName = appLabelSnapshot,
        )
        val token: Long
        val requestMetadata: Map<String, String>
        val requestIdForTracking: String?
        if (payload.metadata["requestType"] == "access") {
            val attempt = requestTracker.beginAccessSend(
                enrollmentKey = settings.durableEnrollmentKeySync(),
                packageId = pkg,
            ) { UUID.randomUUID().toString() } ?: return
            token = attempt.token
            requestIdForTracking = attempt.requestId
            requestMetadata = payload.metadata + ("requestId" to attempt.requestId)
        } else {
            token = requestTracker.beginSend() ?: return
            requestIdForTracking = null
            requestMetadata = payload.metadata
        }
        accessRequestState = requestTracker.state
        scope.launch {
            val sent = runCatching {
                if (!settings.isSignAndUploadAllowed() || consent.isPaused()) {
                    error("request_upload_unavailable")
                }
                api.postInternalAlert(
                    AlertDto(
                        childId = settings.childId(),
                        deviceId = settings.deviceId(),
                        severity = "info",
                        category = "app_blocked",
                        title = payload.title,
                        body = payload.body,
                        metadata = requestMetadata,
                    ),
                )
            }.isSuccess
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                val updated = if (sent) {
                    requestTracker.onSendSuccess(token, requestIdForTracking, System.currentTimeMillis())
                } else {
                    requestTracker.onSendFailure(token)
                }
                if (updated) {
                    accessRequestState = requestTracker.state
                    if (sent) {
                        refreshAccessRequestDecision()
                    }
                }
            }
        }
    }

    private fun openStillOpenTarget(pkg: String?) {
        if (pkg.isNullOrBlank()) {
            openDialer()
            return
        }
        val launch = packageManager.getLaunchIntentForPackage(pkg)?.apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        if (launch != null && runCatching { startActivity(launch) }.isSuccess) {
            finish()
        }
    }

    private fun openParentDialer() {
        when (val decision = CallParentPolicy.decide(rules.cachedRules()?.parentCall?.contacts.orEmpty())) {
            is CallParentDecision.NoNumber -> showNoParentNumberDialog = true
            is CallParentDecision.Dial -> openDialer(decision.phoneE164)
            is CallParentDecision.Choose -> callParentChoices = decision.contacts
        }
    }

    private fun openDialer(phoneE164: String? = null) {
        runCatching {
            startActivity(Intent(Intent.ACTION_DIAL).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                phoneE164?.let { data = Uri.parse(CallParentPolicy.dialUri(it)) }
            })
        }
    }

    private fun openSos() {
        runCatching {
            startActivity(Intent(this, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }

    /** C-03 (#1179, K31 #1196 finding 1): opens the dedicated Ask-a-parent screen for daily-limit time requests. */
    private fun openAskParent() {
        runCatching {
            startActivity(AskParentActivity.intent(this).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }

    private fun formatDurationWords(totalMinutes: Int): String {
        val safe = totalMinutes.coerceAtLeast(0)
        val hours = safe / 60
        val mins = safe % 60
        val hoursText = String.format(java.util.Locale.US, "%d", hours)
        val minsText = String.format(java.util.Locale.US, "%d", mins)
        return when {
            hours > 0 && mins > 0 -> getString(
                R.string.c02_hours_and_minutes,
                resources.getQuantityString(R.plurals.c02_hours, hours, hoursText),
                resources.getQuantityString(R.plurals.c02_minutes, mins, minsText),
            )
            hours > 0 -> resources.getQuantityString(R.plurals.c02_hours, hours, hoursText)
            else -> resources.getQuantityString(R.plurals.c02_minutes, mins, minsText)
        }
    }

    private fun buildC02Copy(label: String, explanation: BlockExplanation): BlockedAppCopy {
        val displayApp = label.ifBlank { request.packageId }
        val isolatedApp = BlockExplainPolicy.ltrIsolate(displayApp)
        val monogram = displayApp.trim().firstOrNull()?.uppercaseChar()?.toString() ?: "O"

        val reasonPill = when (explanation.cause) {
            BlockCause.DAILY_LIMIT -> getString(R.string.c02_reason_daily_limit)
            BlockCause.APP_LIMIT -> getString(R.string.c02_reason_app_limit)
            BlockCause.BEDTIME -> getString(R.string.c02_reason_bedtime)
            BlockCause.SCHOOL -> getString(R.string.c02_reason_school)
            BlockCause.ROUTINE -> explanation.routineName
                ?.let { BlockExplainPolicy.firstStrongIsolate(it) }
                ?: getString(R.string.c02_reason_blocked)
            BlockCause.PAUSED_INTERNET -> getString(R.string.c02_reason_paused_internet)
            BlockCause.APP_BLOCKED -> getString(R.string.c02_reason_blocked)
        }

        val subtitle = when (explanation.cause) {
            BlockCause.DAILY_LIMIT -> {
                val used = explanation.usedMinutes
                val limit = explanation.limitMinutes
                if (used != null && limit != null && limit > 0) {
                    getString(R.string.c02_subtitle_used_of, formatDurationWords(used), formatDurationWords(limit))
                } else {
                    getString(R.string.c02_subtitle_daily_limit)
                }
            }
            BlockCause.APP_LIMIT -> {
                val used = explanation.usedMinutes
                val limit = explanation.limitMinutes
                if (used != null && limit != null && limit > 0) {
                    getString(R.string.c02_subtitle_used_of, formatDurationWords(used), formatDurationWords(limit))
                } else {
                    getString(R.string.c02_subtitle_app_limit, isolatedApp)
                }
            }
            BlockCause.BEDTIME -> getString(R.string.c02_subtitle_bedtime)
            BlockCause.SCHOOL -> getString(R.string.c02_subtitle_school)
            BlockCause.ROUTINE -> explanation.routineName?.let {
                getString(R.string.c02_subtitle_routine, BlockExplainPolicy.firstStrongIsolate(it))
            } ?: getString(R.string.c02_subtitle_blocked)
            BlockCause.PAUSED_INTERNET -> getString(R.string.c02_subtitle_paused_internet)
            BlockCause.APP_BLOCKED -> getString(R.string.c02_subtitle_blocked)
        }

        val backAtValue = explanation.backAtTime?.let { hhMm ->
            val isolatedTime = BlockExplainPolicy.ltrIsolate(hhMm)
            if (explanation.backAtTomorrow) {
                getString(R.string.c02_back_at_tomorrow, isolatedTime)
            } else {
                getString(R.string.c02_back_at_today, isolatedTime)
            }
        }

        val alwaysOpenBadge = getString(R.string.c02_always_open_pill)
        val stillOpenRows = buildList {
            for (pkg in explanation.stillOpenPackages) {
                val resolved = applicationLabel(pkg)?.takeIf { it.isNotBlank() } ?: continue
                add(
                    StillOpenAppUi(
                        packageId = pkg,
                        label = BlockExplainPolicy.ltrIsolate(resolved),
                        badge = alwaysOpenBadge,
                    ),
                )
            }
            add(
                StillOpenAppUi(
                    packageId = null,
                    label = getString(R.string.c02_messages_and_calls),
                    badge = alwaysOpenBadge,
                ),
            )
        }

        val primaryLabel = if (explanation.canAskForMoreTime) {
            getString(R.string.c02_ask_more_time_15)
        } else {
            getString(R.string.c02_ask_to_open, isolatedApp)
        }

        val summary = BlockExplainPolicy.rulesSummary(
            ruleSet = rules.cachedRules(),
            now = ZonedDateTime.now(),
            minutesUsedToday = rules.minutesSnapshot(),
            bonusMinutes = rules.bonusMinutesTodaySnapshot(),
            totalMinutesOverride = rules.totalMinutesUsedToday(),
        )
        val rulesLines = buildList {
            val dailyLimit = summary.dailyLimitMinutes
            if (dailyLimit != null) {
                add(
                    getString(
                        R.string.c02_rules_daily_limit,
                        formatDurationWords(summary.dailyUsedMinutes),
                        formatDurationWords(dailyLimit),
                    ),
                )
            } else if (rules.cachedRules() != null) {
                // #1577: limits <= 0 or >= 1440 show "No limit" (never "24 h").
                add(getString(R.string.c02_rules_daily_limit_no_limit))
            }
            summary.bedtimeWindow?.let { (start, end) ->
                add(
                    getString(
                        R.string.c02_rules_bedtime,
                        BlockExplainPolicy.ltrRange(start, end),
                    ),
                )
            }
            summary.schoolWindow?.let { (start, end) ->
                add(
                    getString(
                        R.string.c02_rules_school,
                        BlockExplainPolicy.ltrRange(start, end),
                    ),
                )
            }
            if (summary.routineNames.isNotEmpty()) {
                val joined = summary.routineNames.joinToString(", ") { BlockExplainPolicy.firstStrongIsolate(it) }
                add(getString(R.string.c02_rules_routines, joined))
            }
        }

        return BlockedAppCopy(
            brandLabel = getString(R.string.brand_header),
            reasonPill = reasonPill,
            monogram = monogram,
            headline = getString(R.string.c02_paused_title, isolatedApp),
            subtitle = subtitle,
            backAgainLabel = getString(R.string.c02_back_again_label),
            backAtValue = backAtValue,
            stillOpenLabel = getString(R.string.c02_still_open_label),
            stillOpenApps = stillOpenRows,
            primaryRequestLabel = primaryLabel,
            requestSendingLabel = getString(R.string.c03_sending),
            requestFailedLine = getString(R.string.c01_request_failed),
            requestSentTitle = getString(R.string.block_request_sent),
            requestWaitingLine = getString(R.string.c02_waiting_reply),
            requestDeniedTitle = getString(R.string.c02_request_kept_blocked_title),
            requestDeniedLine = getString(R.string.c02_request_kept_blocked_line),
            callParentLabel = getString(R.string.c02_call_parent),
            seeMyRulesLabel = getString(R.string.c02_see_my_rules),
            sendSosLabel = getString(R.string.c02_send_sos_row),
            exitHomeLabel = getString(R.string.block_exit_home),
            emergencyNote = getString(R.string.c02_emergency_note),
            rulesSheetTitle = getString(R.string.c02_rules_sheet_title),
            rulesSheetLines = rulesLines,
            rulesSheetEmpty = getString(R.string.c02_rules_none),
            rulesSheetClose = getString(R.string.c02_rules_close),
            slogan = getString(R.string.brand_slogan),
            domain = getString(R.string.brand_domain),
        )
    }

    companion object {
        /** Intent extra: the package that was blocked. */
        const val EXTRA_PACKAGE: String = "package"

        /** Intent extra: block reason (REASON_BLOCKED or REASON_TIME_LIMIT). */
        const val EXTRA_REASON: String = "reason"

        /**
         * Issue #473: the window that fired, when there is one. Absent means the block came from the
         * app's own rule (or a pause, or the blocklist) and the screen keeps its existing copy.
         */
        const val EXTRA_WINDOW_KIND: String = "window_kind"
        const val EXTRA_WINDOW_NAME: String = "window_name"
        const val EXTRA_WINDOW_ENDS: String = "window_ends"

        /** #741 AB01/AB05: names one raise; its repeat carries the same id ([BlockAttemptOnce]). */
        const val EXTRA_RAISE_ID: String = "raise_id"

        /** Process-scoped: the repeat may start a new instance of this screen. */
        private val attemptOnce = BlockAttemptOnce()

        /** Reason value: the app is blocked by a parent rule. */
        const val REASON_BLOCKED: String = "blocked"

        /** Reason value: the app's daily time limit is used up. */
        const val REASON_TIME_LIMIT: String = "time_limit"
        const val REASON_FILTER_LOST: String = "filter_lost"
    }
}

/**
 * Issue #473: the window the launching intent named, or null when it named none.
 *
 * A kind the app does not know (a newer agent's, a typo) reads as null, so the screen shows today's copy
 * rather than half a sentence. The ends time is required for the same reason: a window with no end cannot
 * be described.
 */
private fun windowFrom(intent: Intent): WindowReason? {
    val kind = intent.getStringExtra(BlockActivity.EXTRA_WINDOW_KIND) ?: return null
    val ends = intent.getStringExtra(BlockActivity.EXTRA_WINDOW_ENDS) ?: return null
    val parsed = runCatching { WindowKind.valueOf(kind) }.getOrNull() ?: return null
    return WindowReason(parsed, intent.getStringExtra(BlockActivity.EXTRA_WINDOW_NAME), ends)
}

@Composable
private fun FilterRecoveryScreen(onReconnect: () -> Unit, onExit: () -> Unit) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    BoxWithConstraints(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)) {
        val viewportHeight = maxHeight
        Column(
            modifier = Modifier.fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .heightIn(min = viewportHeight)
                .padding(32.dp),
            verticalArrangement = Arrangement.spacedBy(24.dp, Alignment.CenterVertically),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(
                text = stringResource(R.string.setup_web_filter_disconnected),
                style = MaterialTheme.typography.headlineMedium.copy(
                    textDirection = TextDirection.Unspecified,
                ),
                color = palette.ink,
                textAlign = TextAlign.Center,
            )
            Button(
                onClick = onReconnect,
                shape = RoundedCornerShape(radii.control),
                colors = ButtonDefaults.buttonColors(
                    containerColor = palette.primary,
                    contentColor = palette.onPrimary,
                ),
            ) {
                Text(stringResource(R.string.setup_web_filter_reconnect))
            }
            TextButton(onClick = onExit) {
                Text(stringResource(R.string.block_exit_home), color = palette.primary)
            }
        }
    }
}

@Composable
private fun BlockScreen(
    appLabel: String,
    timeLimit: Boolean,
    window: WindowReason?,
    requestState: AccessRequestUiState,
    onRequestAccess: () -> Unit,
    onExit: () -> Unit,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val spaces = OsraTokens.spaces
    // #489: at targetSdk 35 the screen is drawn edge to edge, so in landscape the title sat under the
    // status bar and the cutout. The root keeps its 32 dp and adds whatever the system bars take.
    // #829 (U30): OsraTheme ground, brand block, 56 dp state badge, calm emergency note, slogan footer.
    BoxWithConstraints(
        modifier = Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing).padding(32.dp),
    ) {
        val viewportHeight = maxHeight
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .heightIn(min = viewportHeight),
            verticalArrangement = Arrangement.SpaceBetween,
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            OsraBrandBlock(brandLabel = stringResource(R.string.brand_header))

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = spaces.xl),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                OsraStateBadge(iconRes = R.drawable.ic_state_lock_24)
                Spacer(modifier = Modifier.height(spaces.lg))
                Text(
                    text = stringResource(
                        if (timeLimit) R.string.block_title_time_limit else R.string.block_title_blocked,
                    ),
                    style = MaterialTheme.typography.headlineMedium.copy(
                        textDirection = TextDirection.Unspecified,
                    ),
                    color = palette.ink,
                    textAlign = TextAlign.Center,
                )
                Spacer(modifier = Modifier.height(spaces.sm))
                Text(
                    text = appLabel,
                    style = MaterialTheme.typography.bodyMedium.copy(
                        textDirection = TextDirection.Unspecified,
                    ),
                    color = palette.muted,
                    textAlign = TextAlign.Center,
                )
                // #473: name the window, so a child in a Study routine and one kept out of school hours stop
                // reading the same sentence. Absent for every other reason, and then nothing is added.
                // #473 review: the words come from resources, so an Arabic phone can show Arabic.
                BlockWindowCopy.line(
                    window = window,
                    bedtime = stringResource(R.string.block_window_bedtime),
                    schoolHours = stringResource(R.string.block_window_school),
                    template = stringResource(R.string.block_window_line),
                )?.let { line ->
                    Spacer(modifier = Modifier.height(spaces.sm))
                    Text(
                        text = line,
                        style = MaterialTheme.typography.bodyMedium.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.muted,
                        textAlign = TextAlign.Center,
                    )
                }
                Spacer(modifier = Modifier.height(spaces.xl))
                when (requestState) {
                    AccessRequestUiState.WAITING -> {
                        Text(
                            text = stringResource(R.string.block_request_sent),
                            style = MaterialTheme.typography.labelLarge.copy(
                                textDirection = TextDirection.Unspecified,
                            ),
                            color = palette.ok,
                            textAlign = TextAlign.Center,
                        )
                    }
                    AccessRequestUiState.DENIED -> {
                        Surface(
                            modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(radii.control),
                            color = palette.warnContainer,
                            contentColor = palette.onWarnContainer,
                        ) {
                            Text(
                                text = stringResource(R.string.c02_request_kept_blocked_line),
                                modifier = Modifier.padding(horizontal = spaces.md, vertical = spaces.sm),
                                style = MaterialTheme.typography.bodySmall.copy(
                                    textDirection = TextDirection.Unspecified,
                                ),
                                textAlign = TextAlign.Center,
                            )
                        }
                    }
                    AccessRequestUiState.IDLE,
                    AccessRequestUiState.SENDING,
                    AccessRequestUiState.FAILED,
                    -> {
                        if (requestState == AccessRequestUiState.FAILED) {
                            Surface(
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(radii.control),
                                color = palette.warnContainer,
                                contentColor = palette.onWarnContainer,
                            ) {
                                Text(
                                    text = stringResource(R.string.c01_request_failed),
                                    modifier = Modifier.padding(horizontal = spaces.md, vertical = spaces.sm),
                                    style = MaterialTheme.typography.bodySmall.copy(
                                        textDirection = TextDirection.Unspecified,
                                    ),
                                    textAlign = TextAlign.Center,
                                )
                            }
                            Spacer(modifier = Modifier.height(spaces.sm))
                        }
                        Button(
                            onClick = onRequestAccess,
                            enabled = requestState != AccessRequestUiState.SENDING,
                            modifier = Modifier.fillMaxWidth().heightIn(min = OsraTokens.sizes.primaryButtonHeight),
                            shape = RoundedCornerShape(radii.control),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = palette.primary,
                                contentColor = palette.onPrimary,
                            ),
                        ) {
                            Text(
                                text = stringResource(
                                    if (requestState == AccessRequestUiState.SENDING) {
                                        R.string.c03_sending
                                    } else {
                                        R.string.block_request_access
                                    },
                                ),
                                style = MaterialTheme.typography.labelLarge.copy(
                                    textDirection = TextDirection.Unspecified,
                                ),
                                textAlign = TextAlign.Center,
                            )
                        }
                    }
                }
                Spacer(modifier = Modifier.height(spaces.md))
                TextButton(
                    onClick = onExit,
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text(
                        text = stringResource(R.string.block_exit_home),
                        style = MaterialTheme.typography.labelLarge.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.primary,
                        textAlign = TextAlign.Center,
                    )
                }
                Spacer(modifier = Modifier.height(spaces.md))
                OsraEmergencyNoteBox(text = stringResource(R.string.lock_emergency_note))
            }

            OsraSloganFooter(
                slogan = stringResource(R.string.brand_slogan),
                domain = stringResource(R.string.brand_domain),
            )
        }
    }
}
