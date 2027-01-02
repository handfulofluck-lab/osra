package com.familyshield.agent.setup

import com.familyshield.agent.BuildConfig
import com.familyshield.agent.R
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import android.text.InputType
import android.util.Log
import android.view.View
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.platform.ViewCompositionStrategy
import androidx.compose.ui.res.stringResource
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.familyshield.agent.ui.pairing.ChecklistCopy
import com.familyshield.agent.ui.pairing.ChecklistRowUi
import com.familyshield.agent.ui.pairing.FamilyAgreementCopy
import com.familyshield.agent.ui.pairing.FamilyRuleItemCopy
import com.familyshield.agent.ui.pairing.FamilyRulesCardCopy
import com.familyshield.agent.ui.pairing.OnboardingChecklistScreen
import com.familyshield.agent.ui.pairing.OnboardingFamilyAgreementScreen
import com.familyshield.agent.ui.pairing.OnboardingLoadingScreen
import com.familyshield.agent.ui.pairing.OnboardingPairingStepScreen
import com.familyshield.agent.ui.pairing.OnboardingPermissionStepScreen
import com.familyshield.agent.ui.pairing.OnboardingWelcomeScreen
import com.familyshield.agent.ui.pairing.PairingStepCopy
import com.familyshield.agent.ui.pairing.PermissionStepCopy
import com.familyshield.agent.ui.pairing.RestrictedSettingsGuideCopy
import com.familyshield.agent.ui.pairing.RoadmapCardCopy
import com.familyshield.agent.ui.pairing.ScannedPairingReviewCopy
import com.familyshield.agent.ui.pairing.SetupPinCopy
import com.familyshield.agent.ui.pairing.SetupPinScreen
import com.familyshield.agent.ui.pairing.SetupProtectCopy
import com.familyshield.agent.ui.pairing.SetupProtectScreen
import com.familyshield.agent.ui.pairing.SetupStage
import com.familyshield.agent.ui.pairing.TransparencyCardCopy
import com.familyshield.agent.ui.pairing.TransparencyItemCopy
import com.familyshield.agent.ui.pairing.WelcomeCopy
import com.familyshield.agent.ui.theme.ChildUxFlags
import com.familyshield.agent.ui.theme.OsraTheme
import com.familyshield.agent.commands.CommandPollWorker
import com.familyshield.agent.comms.CommsCapture
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.RuleEngine
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WorkScheduler
import com.familyshield.agent.update.ChildUpdateSchedule
import com.familyshield.agent.network.DeviceUnlinker
import com.familyshield.agent.network.ServerUrls
import com.familyshield.agent.network.dto.ParentCallContactDto
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.ui.callparent.CallParentChooser
import com.familyshield.agent.ui.callparent.CallParentDecision
import com.familyshield.agent.ui.callparent.CallParentNoNumberDialog
import com.familyshield.agent.ui.callparent.CallParentPolicy
import com.familyshield.agent.security.AdminEnrolmentMessages
import com.familyshield.agent.security.AdminEnrolmentPolicy
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.security.Digits
import com.familyshield.agent.security.EnrolmentOutcome
import com.familyshield.agent.security.ParentPin
import com.familyshield.agent.security.ParentPinSetReport
import com.familyshield.agent.security.ParentPinStatus
import com.familyshield.agent.security.ParentPinStore
import com.familyshield.agent.security.ProtectionStatusNote
import com.familyshield.agent.security.ProtectionTier
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.security.TamperPolicy
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.services.LocationService
import com.familyshield.agent.services.LocationStartPolicy
import com.familyshield.agent.ui.parent.ParentSettingsCopy
import com.familyshield.agent.ui.parent.ParentSettingsLine
import com.familyshield.agent.ui.parent.ParentSettingsRow
import com.familyshield.agent.ui.parent.ParentSettingsScreen
import com.familyshield.agent.ui.parent.ParentSettingsTone
import com.familyshield.agent.ui.parent.ProtectionOffCopy
import com.familyshield.agent.ui.parent.ProtectionOffScreen
import dagger.hilt.android.AndroidEntryPoint
import java.util.concurrent.TimeUnit
import javax.inject.Inject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject

/**
 * Launcher pairing flow (§14.2): claims a 6-digit code against a configurable server, stores the
 * device identity in AgentSettings, then starts LocationService and schedules the workers. Already
 * paired devices land on a status screen with a Re-pair option. Plain views (no Compose) to keep
 * the setup screen dependency-free.
 */
@AndroidEntryPoint
class PairingActivity : ComponentActivity() {

    @Inject lateinit var settings: AgentSettings
    @Inject lateinit var rules: RuleRepository
    @Inject lateinit var pinStore: ParentPinStore
    @Inject lateinit var deviceAdmin: DeviceAdminManager
    @Inject lateinit var consent: com.familyshield.agent.data.ConsentState
    /** ADR-0034 A2: a new phone is described from its first minute, beside the claim it makes. */
    @Inject lateinit var capabilityReporter: com.familyshield.agent.capabilities.CapabilityReporter

    /** ADR-0039 D1: detects whether another OSRA Kids edition is installed alongside this app. */
    private val duplicateAgentDetector by lazy {
        com.familyshield.agent.capabilities.DuplicateAgentDetector(this)
    }

    /** Issue #229: re-check the call/SMS grants on a permission result and on every resume. */
    @Inject lateinit var commsCapture: CommsCapture

    /** C-01 (#1179): time-request posting for Child home (reuses injected [rules] above). */
    @Inject lateinit var api: com.familyshield.agent.network.ApiService

    /** When the admin sheet was launched, so a self-closing refusal can be told from a parent's Cancel. */
    private var adminSheetLaunchedAtMs = 0L

    /**
     * Animated permission guide (Full staging builds, Karim 4 Dec 2026). Whatever the guide returns
     * (Continue, Skip, no guide for this phone, Back), the permission screen opens exactly as before.
     */
    private var pendingGuideGrant: OnboardingPolicy.Grant? = null

    /**
     * #1560: set once Accessibility settings were opened from setup. If the child returns and the
     * service is still not bound, [RestrictedSettingsPolicy.requiresGuide] shows the restricted-settings
     * guide even when the AppOp is unreadable on an unspecified/other install source.
     */
    private var accessibilitySettingsOpened = false
    private val guideLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        closeParentSettingsIfReturnIsStale()
        // The guide echoes the grant back; Back press returns none, so fall back to the pending grant,
        // which survives recreation through saved state.
        val name = PermissionGuideGate.grantAfterGuide(
            resultGrant = result.data?.getStringExtra(PermissionGuideGate.EXTRA_GRANT),
            pendingGrant = pendingGuideGrant?.name,
        )
        pendingGuideGrant = null
        OnboardingPolicy.Grant.values().firstOrNull { it.name == name }?.let { triggerGrant(it) }
    }

    /**
     * ADR-0010: the OS "activate device admin" screen. The stale-Knox state (#186) is named only when
     * the sheet itself refused as "Admin is already added" (#188) — a returned sheet with no admin
     * and Knox merely present is the ordinary not-granted case. Every other answer keeps the old
     * behaviour.
     */
    private val deviceAdminLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        closeParentSettingsIfReturnIsStale()
        ownPromptResultPending = false
        deviceAdmin.applyUninstallProtection()
        val elapsedMs = if (adminSheetLaunchedAtMs == 0L) {
            Long.MAX_VALUE
        } else {
            SystemClock.elapsedRealtime() - adminSheetLaunchedAtMs
        }
        adminSheetLaunchedAtMs = 0L
        val alreadyAddedRefusal = AdminEnrolmentPolicy.isAlreadyAddedRefusal(
            resultOk = result.resultCode == RESULT_OK,
            elapsedSinceLaunchMs = elapsedMs,
        )
        val outcome = deviceAdmin.enrolmentOutcome(
            sheetReturned = true,
            alreadyAddedRefusal = alreadyAddedRefusal,
        )
        if (outcome == EnrolmentOutcome.STALE_KNOX_ADMIN) {
            showStaleKnoxAdmin()
            return@registerForActivityResult
        }
        // #1289: the setup flow is what granted admin here, so record it before the pairing screen renders.
        // `WipeDetector` reads this marker and stops reading "admin, unpaired, no PIN" as a `pm clear`; the
        // marker lives in our DataStore, which a real `pm clear` erases, so the real wipe is still flagged.
        // The write is committed synchronously (Hydrogen's #1473 review): `onPermissionOrActionReturned()` and the
        // `onResume()` right after it both read the marker, and a launched write raced them into the false banner.
        if (deviceAdmin.isAdminActive()) {
            settings.markSetupAdminGrantedSync()
        }
        onPermissionOrActionReturned()
    }

    /** Launches the admin sheet through one place, so every return can be timed (issue #188). */
    private fun launchAdminSheet() {
        awaitingExternalSetupReturn = true
        ownPromptResultPending = true
        adminSheetLaunchedAtMs = SystemClock.elapsedRealtime()
        deviceAdminLauncher.launch(deviceAdmin.requestAdminIntent())
    }

    /**
     * ADR-0021 decision 6 (#442): the disclosure before Accessibility, background location and the web filter.
     * Every route in this screen goes through [requestDisclosure], and only an agreed topic reaches
     * [openAfterAgreement]. Not now returns to the setup list, or to parent settings when it was opened there.
     */
    private val disclosureLauncher = registerForActivityResult(DisclosureActivity.Contract()) { agreed ->
        closeParentSettingsIfReturnIsStale()
        ownPromptResultPending = false
        val asked = disclosureAsked
        disclosureAsked = null
        if (agreed != null) {
            whenResumed { openAfterAgreement(agreed) }
        } else {
            if (asked == DisclosureTopic.APP_INFO) declineAppInfo()
            activeGuidedStage = DisclosureTopic.stageAfterNotNow(activeGuidedStage)
            forceChecklistView = activeGuidedStage == GuidedStage.CHECKLIST
        }
    }

    private fun requestDisclosure(topic: DisclosureTopic) = whenResumed {
        awaitingExternalSetupReturn = true
        ownPromptResultPending = true
        disclosureAsked = topic
        disclosureOpenedWithoutPairing = hasNoPairing()
        disclosureLauncher.launch(topic)
    }

    /** The topic on screen: Not now and Back return no topic, and only [DisclosureTopic.APP_INFO] keeps a no. */
    private var disclosureAsked: DisclosureTopic? = null

    /** #442: the pairing can be removed while the question is on screen, see [AppInfoSharing.answerCounts]. */
    private var disclosureOpenedWithoutPairing = false

    /** #442: app information stays on the phone until someone agrees. The setup list can ask again. */
    private fun declineAppInfo() {
        val noPairing = hasNoPairing()
        if (!AppInfoSharing.answerCounts(disclosureOpenedWithoutPairing, noPairing)) return
        AppInfoSharing.decline(this, beforePairing = noPairing)
        skippedPermissionSteps.add(OnboardingPolicy.Grant.USAGE_ACCESS)
        sendAppInfoState()
    }

    /** Only a clear "no pairing" counts: an answer on a phone that can't tell is not carried into the next pairing. */
    private fun hasNoPairing(): Boolean = PairingClassifier.canStartSave(settings.currentDecisionSnapshot())

    private fun xiaomiConfirmedFor(): String? =
        MiuiAutostartPolicy.confirmedFor(noPairing = hasNoPairing(), childId = runCatching { settings.childIdSync() }.getOrNull())

    /** #442: tells the server now, and after Agree sends the first list, instead of at the next 15-minute tick. */
    private fun sendAppInfoState() {
        lifecycleScope.launch {
            if (!settings.isSignAndUploadAllowed()) return@launch
            val entry = dagger.hilt.android.EntryPointAccessors.fromApplication(
                applicationContext,
                com.familyshield.agent.di.WorkerEntryPoint::class.java,
            )
            entry.usageReporter().aggregateAndUpload()
            entry.installedAppsReporter().reportIfChanged()
        }
    }

    /**
     * #442: a phone that was paired before this build. Whether its app list and screen time are shared is the parent's
     * decision, so nothing asks by itself: Child Home shows "Finish setup", and the question opens after the parent
     * PIN. Until then nothing is sent, and the server keeps the last list it has. After an answer the setup list asks.
     */
    private fun askAppInfoAfterPin() {
        if (AppInfoSharing.choice(this) == AppInfoSharing.Choice.UNDECIDED) requestDisclosure(DisclosureTopic.APP_INFO)
    }

    /**
     * An activity result arrives before `onResume`, and `onResume` clears the "own prompt is open" flags. A prompt
     * opened straight from a result would lose them, and `onStop` would then close parent settings or the setup
     * step behind it. So a prompt that follows a result waits until `onResume` has run.
     */
    private var onNextResume: (() -> Unit)? = null

    private fun whenResumed(action: () -> Unit) {
        if (activityResumed) action() else onNextResume = action
    }

    /** Plan 1.4: the OS VPN consent dialog; on OK the sinkhole starts and comes back on every boot. */
    private val vpnConsentLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        closeParentSettingsIfReturnIsStale()
        ownPromptResultPending = false
        com.familyshield.agent.vpn.VpnState.endOwnConsent()
        if (result.resultCode == RESULT_OK) {
            com.familyshield.agent.vpn.VpnState.setEnabled(this, true)
            com.familyshield.agent.vpn.FilterVpnService.start(this)
        }
        onPermissionOrActionReturned()
    }

    private fun launchVpnConsent(intent: Intent) {
        awaitingExternalSetupReturn = true
        ownPromptResultPending = true
        com.familyshield.agent.vpn.VpnState.beginOwnConsent()
        runCatching { vpnConsentLauncher.launch(intent) }
            .onFailure { com.familyshield.agent.vpn.VpnState.endOwnConsent() }
    }

    /** ADR-0010: parent-PIN gate for Re-pair / Remove protection; RESULT_OK means the PIN was verified. */
    private var pendingGuardedAction: (() -> Unit)? = null
    private val guardLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        closeParentSettingsIfReturnIsStale()
        ownPromptResultPending = false
        val action = pendingGuardedAction
        pendingGuardedAction = null
        if (result.resultCode == RESULT_OK) {
            // osra-security#143: the PIN was verified just now, however long the prompt was open. That is the
            // fresh authorization, so the window counts from here and the resume that follows keeps the screen
            // this result opens.
            ownPromptOpenedAtElapsedMs = SystemClock.elapsedRealtime()
            action?.invoke()
        } else {
            DeviceSetupHandoffGate.clear()
            ParentSettingsConfigChangeCarry.clear()
            // #1705: a PIN prompt that was not passed closes parent settings, so the resume that follows
            // cannot keep an unlocked screen on display.
            forceLegacyStatusView = false
            legacyStatusVisible = false
            restoredParentSettingsFromConfigChange = false
        }
    }

    // NOTE: READ_CALL_LOG/READ_SMS are dangerous permissions; the request is optional (the agent
    // stays in log-only skip mode without them) so pairing never blocks on it. Issue #229: the
    // registration that failed at start without the permission is retried here, and one harvest
    // runs at once, so a grant takes effect without a reboot.
    private val commsPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions(),
    ) { onCommsPermissionsResult() }

    private fun launchCommsPermissions() {
        awaitingExternalSetupReturn = true
        TamperState.beginOwnPermissionPrompt()
        runCatching { commsPermissionLauncher.launch(COMMS_PERMISSIONS) }
            .onFailure { TamperState.endOwnPermissionPrompt() }
    }

    /**
     * #1287 finding 5: the step was rendered once, so after granting, "Allow calls and texts" stayed on screen as
     * if it were still needed. The result retries the registration (as before) and re-renders the agreement stage
     * so the ask disappears. Named so the wiring test can bind to this handler rather than to a brace shape.
     */
    private fun onCommsPermissionsResult() {
        closeParentSettingsIfReturnIsStale()
        TamperState.endOwnPermissionPrompt()
        commsCapture.onPermissionsChanged()
        if (activeGuidedStage == GuidedStage.COMPLETE) showComplete()
    }

    /** `elapsedRealtime` of the last question to Android about location or notifications. */
    private var askedAndroidAtMs = 0L
    private var askedForPreciseLocation = false
    private var couldExplainPreciseLocation = false

    private val locationPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions(),
    ) { permissions ->
        closeParentSettingsIfReturnIsStale()
        TamperState.endOwnPermissionPrompt()
        val granted = permissions[android.Manifest.permission.ACCESS_FINE_LOCATION] == true ||
            permissions[android.Manifest.permission.ACCESS_COARSE_LOCATION] == true
        if (ApproximateLocation.needsAppInfoPage(
                wasOnlyApproximate = askedForPreciseLocation,
                hasFineNow = grants.holds(android.Manifest.permission.ACCESS_FINE_LOCATION),
                couldExplainBefore = couldExplainPreciseLocation,
                couldExplainAfter = shouldShowRequestPermissionRationale(android.Manifest.permission.ACCESS_FINE_LOCATION),
                answeredAfterMs = android.os.SystemClock.elapsedRealtime() - askedAndroidAtMs,
            )
        ) {
            askedForPreciseLocation = false
            awaitingExternalSetupReturn = true
            runCatching { openSettingsPage(grants.appInfoIntent()) }
            return@registerForActivityResult
        }
        lifecycleScope.launch {
            if (granted) {
                // Short yield so the activity window is fully resumed before starting FGS
                kotlinx.coroutines.delay(200)
                startLocationServiceIfPermitted()
                // Plan 1.6: background location is a second, separate OS prompt on Android 10+.
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                    ContextCompat.checkSelfPermission(this@PairingActivity, android.Manifest.permission.ACCESS_BACKGROUND_LOCATION) != PackageManager.PERMISSION_GRANTED
                ) {
                    launchBackgroundLocationPermission()
                    return@launch
                }
            }
            onPermissionOrActionReturned()
        }
    }

    private val backgroundLocationLauncher = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        closeParentSettingsIfReturnIsStale()
        TamperState.endOwnPermissionPrompt()
        onPermissionOrActionReturned()
    }

    private var notificationsAnsweredBefore = false
    private var couldExplainNotifications = false

    /** Yes, no, or no question at all: each is an answer, and the setup goes on. */
    private val notificationPermissionLauncher = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        closeParentSettingsIfReturnIsStale()
        TamperState.endOwnPermissionPrompt()
        val openSettings = NotificationQuestion.needsSettingsPage(
            granted = granted,
            answeredBefore = notificationsAnsweredBefore,
            couldExplainBefore = couldExplainNotifications,
            couldExplainAfter = shouldShowRequestPermissionRationale(android.Manifest.permission.POST_NOTIFICATIONS),
            answeredAfterMs = android.os.SystemClock.elapsedRealtime() - askedAndroidAtMs,
        )
        NotificationQuestion.markAnswered(this)
        skippedPermissionSteps.add(OnboardingPolicy.Grant.NOTIFICATIONS)
        if (openSettings) openNotificationSettings() else onPermissionOrActionReturned()
    }

    private fun requestNotifications() {
        notificationsAnsweredBefore = NotificationQuestion.isAnswered(this)
        if (Build.VERSION.SDK_INT < 33 || grants.holds(android.Manifest.permission.POST_NOTIFICATIONS)) {
            NotificationQuestion.markAnswered(this)
            openNotificationSettings()
            return
        }
        couldExplainNotifications = shouldShowRequestPermissionRationale(android.Manifest.permission.POST_NOTIFICATIONS)
        awaitingExternalSetupReturn = true
        TamperState.beginOwnPermissionPrompt()
        askedAndroidAtMs = android.os.SystemClock.elapsedRealtime()
        runCatching { notificationPermissionLauncher.launch(android.Manifest.permission.POST_NOTIFICATIONS) }
            .onFailure { TamperState.endOwnPermissionPrompt() }
    }

    private fun openNotificationSettings() {
        awaitingExternalSetupReturn = true
        runCatching { openSettingsPage(NotificationQuestion.settingsIntent(this)) }
    }

    private fun launchBackgroundLocationPermission() {
        awaitingExternalSetupReturn = true
        // Android 11+ answers this request on a Settings page that stays open after the choice.
        watchForReturn(OnboardingPolicy.Grant.LOCATION)
        TamperState.beginOwnPermissionPrompt()
        runCatching { backgroundLocationLauncher.launch(android.Manifest.permission.ACCESS_BACKGROUND_LOCATION) }
            .onFailure { TamperState.endOwnPermissionPrompt() }
    }

    /**
     * Roadmap 3.2: the QR scanner returns the raw string only. Parsing, the review card and the
     * explicit confirm stay in this activity, so a scan can never post a pairing request by itself.
     */
    private val scanLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        closeParentSettingsIfReturnIsStale()
        val prefillServer = formServer?.text?.toString() ?: composeServer
        val prefillCode = formCode?.text?.toString() ?: composeCode
        val prefillName = formName?.text?.toString() ?: composeName
        val raw = result.data?.getStringExtra(PairQrScanActivity.EXTRA_RAW)
        if (result.resultCode == RESULT_OK && raw != null) {
            when (val state = scanFlow.scan(raw)) {
                is PairingScanFlow.State.Review -> showForm(prefillName = prefillName, scanned = state.payload)
                is PairingScanFlow.State.Rejected -> {
                    // The reason is a technical message, and the Arabic line has no placeholder for it: log it.
                    android.util.Log.w("PairingActivity", "QR rejected: ${state.reason}")
                    showForm(prefillServer, prefillCode, prefillName, scanError = getString(R.string.pair_qr_invalid))
                }
                PairingScanFlow.State.Idle -> showForm(prefillServer, prefillCode, prefillName)
            }
            return@registerForActivityResult
        }
        scanFlow.cancel()
        val message = result.data?.getStringExtra(PairQrScanActivity.EXTRA_ERROR)
            ?: if (result.resultCode == RESULT_OK) {
                getString(R.string.pair_scan_empty)
            } else {
                null
            }
        showForm(prefillServer, prefillCode, prefillName, scanError = message)
    }

    /** Plan 1.6: live grant state, asked of the OS on every render. */
    private val grants: GrantChecks by lazy { GrantChecks(this, deviceAdmin) }
    private val batteryWayOut by lazy { BatteryWayOut(applicationContext, deviceAdmin) }

    private fun hasOnlyApproximateLocation(): Boolean = ApproximateLocation.isOnlyApproximate(
        hasFine = grants.holds(android.Manifest.permission.ACCESS_FINE_LOCATION),
        hasCoarse = grants.holds(android.Manifest.permission.ACCESS_COARSE_LOCATION),
    )

    /** The location step has nothing left to ask but "exact or approximate" (#2100). */
    private fun asksForPreciseLocation(row: OnboardingPolicy.Row): Boolean =
        row.grant == OnboardingPolicy.Grant.LOCATION && !row.granted &&
            grants.isGranted(row.grant) && hasOnlyApproximateLocation()

    private fun currentOnboardingRows(): List<OnboardingPolicy.Row> {
        val rows = OnboardingPolicy.rows(
            BuildConfig.CAPTURE_NOTIFICATIONS,
            Build.MANUFACTURER,
            batterySwitchAvailable = grants.batterySwitchAvailable(),
        ) { grants.isGranted(it) }
            .let { OnboardingPolicy.withAppInfoChoice(it, AppInfoSharing.choice(this)) }
            .let {
                NotificationQuestion.withAnswer(
                    it,
                    open = !NotificationQuestion.isAnswered(this) &&
                        !SetupCompletionStore.isCompletedForDevice(this, settings.deviceIdSync()),
                )
            }
            .let { ApproximateLocation.withChoice(it, hasOnlyApproximateLocation(), ApproximateLocation.isKept(this)) }
        val update = ChildUpdateSchedule.reportState(this) ?: return rows
        return rows + OnboardingPolicy.Row(OnboardingPolicy.Grant.INSTALL_UPDATES, update.installPermission)
    }

    private fun syncRecentsExclusion() {
        if (!MiuiBackgroundPopupPolicy.isXiaomiFamily(Build.MANUFACTURER)) return
        val paired = settings.isManagedWhenAlreadyActiveSync()
        val setupCompleted = SetupCompletionStore.isCompletedForDevice(this, settings.deviceIdSync())
        val exclude = RecentsExclusionPolicy.shouldExcludeFromRecents(Build.MANUFACTURER, paired, setupCompleted)
        runCatching {
            getSystemService(android.app.ActivityManager::class.java)
                ?.appTasks
                ?.forEach { it.setExcludeFromRecents(exclude) }
        }
    }

    /** Roadmap 3.2: scan → review → confirm, with no pairing request until [PairingScanFlow.confirm]. */
    // Plan 2.7: a release build pairs only with OSRA's own servers (PairingApproval.isReleasePairingHost).
    private val scanFlow = PairingScanFlow(releaseHostsOnly = !BuildConfig.DEBUG)

    /** The live form fields, so a scanner cancel restores exactly what the parent had typed. */
    private var formServer: EditText? = null
    private var formCode: EditText? = null
    private var formName: EditText? = null
    private var composeServer: String = ""
    private var composeCode: String = ""
    private var composeName: String = ""

    private var shownUpdate: String? = null
    private lateinit var root: LinearLayout

    /** The page's own margin inside the bars; Compose pages bring their own and use 0. */
    private var pagePadding = 0
    private var systemBars = androidx.core.graphics.Insets.NONE

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            // #440 follow-up: Android 15 is edge to edge at targetSdk 35; keep the title clear of the clock.
            androidx.core.view.ViewCompat.setOnApplyWindowInsetsListener(this) { _, insets ->
                systemBars = insets.getInsets(
                    androidx.core.view.WindowInsetsCompat.Type.systemBars() or
                        androidx.core.view.WindowInsetsCompat.Type.displayCutout() or
                        androidx.core.view.WindowInsetsCompat.Type.ime(),
                )
                padRoot(pagePadding)
                // The root has made the room, so a Compose page inside must not add it a second time.
                androidx.core.view.WindowInsetsCompat.CONSUMED
            }
        }
        setContentView(root)
        showLoading()
        // Roadmap 3.2: a rotation must not lose a scanned review; the encoded payload is re-validated
        // through the same state machine, so a tampered bundle cannot smuggle a different code in.
        val restoredScan = savedInstanceState?.getString(KEY_SCANNED_QR)
            ?.let { runCatching { PairQrPayload.decode(it, releaseHostsOnly = !BuildConfig.DEBUG) }.getOrNull() }
        restoredScan?.let { scanFlow.scan(it.encode()) }
        // #433 review (c): the fields are built in code and save no state of their own, so a fold or a
        // rotation used to bring the form back empty — on the QR review, the typed device name was lost
        // and the phone registered under its model. What was typed comes back with the form.
        val typedServer = savedInstanceState?.getString(KEY_TYPED_SERVER).orEmpty()
        val typedCode = savedInstanceState?.getString(KEY_TYPED_CODE).orEmpty()
        val typedName = savedInstanceState?.getString(KEY_TYPED_NAME).orEmpty()
        welcomeCompleted = savedInstanceState?.getBoolean(KEY_WELCOME_COMPLETED, false) ?: false
        activeGuidedStage = savedInstanceState?.getString(KEY_GUIDED_STAGE)
            ?.let { name -> GuidedStage.values().firstOrNull { it.name == name } }
        guidedFirstRun = savedInstanceState?.getBoolean(KEY_GUIDED_FIRST_RUN, true) ?: true
        forceChecklistView = savedInstanceState?.getBoolean(KEY_FORCE_CHECKLIST_VIEW, false) ?: false
        awaitingExternalSetupReturn = savedInstanceState?.getBoolean(KEY_AWAITING_EXTERNAL_RETURN, false) ?: false
        pairedInThisVisit = savedInstanceState?.getBoolean(KEY_PAIRED_IN_THIS_VISIT, false) ?: false
        accessibilitySettingsOpened = savedInstanceState?.getBoolean(KEY_ACCESSIBILITY_SETTINGS_OPENED, false) ?: false
        pendingGuideGrant = savedInstanceState?.getString(KEY_PENDING_GUIDE_GRANT)
            ?.let { name -> OnboardingPolicy.Grant.values().firstOrNull { it.name == name } }
        disclosureAsked = DisclosureTopic.fromName(savedInstanceState?.getString(KEY_DISCLOSURE_ASKED))
        disclosureOpenedWithoutPairing = savedInstanceState?.getBoolean(KEY_DISCLOSURE_WITHOUT_PAIRING, false) ?: false
        savedInstanceState?.getStringArrayList(KEY_SKIPPED_GRANTS)?.forEach { name ->
            OnboardingPolicy.Grant.values().firstOrNull { it.name == name }?.let { skippedPermissionSteps.add(it) }
        }
        onBackPressedDispatcher.addCallback(this, guidedBackCallback)
        val openedDeviceSetup = consumeOpenDeviceSetupIntent(intent)
        val restoredParentSettings = if (savedInstanceState == null) {
            ParentSettingsConfigChangeCarry.clear()
            false
        } else {
            savedInstanceState.getBoolean(KEY_LEGACY_STATUS_VISIBLE, false) &&
                ParentSettingsConfigChangeCarry.consume(settings.deviceIdSync())
        }
        val parentSettingsAuthorizedOnCreate = openedDeviceSetup || restoredParentSettings
        if (parentSettingsAuthorizedOnCreate) {
            forceLegacyStatusView = true
            legacyStatusVisible = true
            restoredParentSettingsFromConfigChange = true
        }
        // #1754: Observe process-scoped Re-pair handoff state so fold/rotation during handoff still
        // updates the recreated Activity on completion or failure without capturing stale Activity lambdas.
        lifecycleScope.launch {
            RepairHandoffCoordinator.state.collect { handoffState ->
                applyRepairHandoffState(handoffState)
            }
        }
        // NOTE: reading the token (not the cache) — a fresh process has empty caches.
        lifecycleScope.launch {
            if (RepairHandoffCoordinator.recoverPendingIfNeeded(applicationContext, settings)) {
                activeGuidedStage = null
                skippedPermissionSteps.clear()
                showForm()
                return@launch
            }
            when (resolvePairingUiRoute(settings.classifyPairingState())) {
                PairingUiRoute.PAIRED_ACTIVE -> {
                    val devId = settings.deviceId()
                    SetupCompletionStore.seedUpgradeLatchIfNeeded(this@PairingActivity, devId)
                    val pinStatus = resolvePinStatusOnce(devId)
                    val restoredStage = SetupResumePolicy.resolvePairedStage(pinStatus, activeGuidedStage)
                    if (restoredStage == null) {
                        showTemporarilyUnavailableRetry()
                        return@launch
                    }
                    val stage = if (savedInstanceState == null && isLauncherIntent(intent) && !forceLegacyStatusView && !awaitingExternalSetupReturn) {
                        SetupResumePolicy.resolvePairedLaunchStage(
                            pinStatus = pinStatus,
                            activeStage = restoredStage,
                            openDeviceSetup = false,
                            returningFromSetupPrompt = false,
                        )
                    } else {
                        restoredStage
                    }
                    if (stage == null) {
                        showTemporarilyUnavailableRetry()
                        return@launch
                    }
                    if (SetupResumePolicy.shouldKeepParentSettingsOnCreate(
                            pinConfigured = pinStatus == ParentPinStatus.SET,
                            stage = stage,
                            parentSettingsAuthorized = forceLegacyStatusView ||
                                (parentSettingsAuthorizedOnCreate && legacyStatusVisible),
                        )
                    ) {
                        forceLegacyStatusView = true
                        showStatus()
                    } else {
                        renderStage(stage)
                    }
                }
                PairingUiRoute.TEMPORARILY_UNAVAILABLE_RETRY -> showTemporarilyUnavailableRetry()
                PairingUiRoute.PAIRING_REQUIRED_RECONNECT ->
                    showForm(scanError = if (dataClearedDetected()) null else getString(R.string.pairing_secure_store_failed))
                PairingUiRoute.UNPAIRED -> {
                    SetupCompletionStore.markUpgradeMigrated(this@PairingActivity)
                    val hasTypedOrScanned = restoredScan != null ||
                        typedServer.isNotEmpty() || typedCode.isNotEmpty() || typedName.isNotEmpty()
                    renderUnpairedStage(
                        prefillServer = typedServer,
                        prefillCode = typedCode,
                        prefillName = typedName,
                        scanned = restoredScan,
                        hasTypedOrScanned = hasTypedOrScanned,
                    )
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (consumeOpenDeviceSetupIntent(intent)) {
            lifecycleScope.launch {
                when (resolvePairingUiRoute(settings.classifyPairingState())) {
                    PairingUiRoute.PAIRED_ACTIVE -> showStatus()
                    PairingUiRoute.TEMPORARILY_UNAVAILABLE_RETRY -> showTemporarilyUnavailableRetry()
                    PairingUiRoute.PAIRING_REQUIRED_RECONNECT ->
                        showForm(scanError = if (dataClearedDetected()) null else getString(R.string.pairing_secure_store_failed))
                    PairingUiRoute.UNPAIRED -> Unit
                }
            }
            return
        }
        if (isLauncherIntent(intent)) {
            lifecycleScope.launch {
                when (resolvePairingUiRoute(settings.classifyPairingState())) {
                    PairingUiRoute.PAIRED_ACTIVE -> {
                        val stage = SetupResumePolicy.resolvePairedLaunchStage(
                            pinStatus = resolvePinStatusOnce(),
                            activeStage = activeGuidedStage,
                            openDeviceSetup = false,
                            returningFromSetupPrompt = false,
                        )
                        if (stage == null) {
                            showTemporarilyUnavailableRetry()
                            return@launch
                        }
                        ParentSettingsConfigChangeCarry.clear()
                        forceLegacyStatusView = false
                        legacyStatusVisible = false
                        restoredParentSettingsFromConfigChange = false
                        awaitingExternalSetupReturn = false
                        renderStage(stage)
                    }
                    PairingUiRoute.TEMPORARILY_UNAVAILABLE_RETRY -> showTemporarilyUnavailableRetry()
                    PairingUiRoute.PAIRING_REQUIRED_RECONNECT ->
                        showForm(scanError = if (dataClearedDetected()) null else getString(R.string.pairing_secure_store_failed))
                    PairingUiRoute.UNPAIRED -> Unit
                }
            }
        }
    }

    private fun isLauncherIntent(incoming: Intent?): Boolean =
        incoming?.action == Intent.ACTION_MAIN && incoming.hasCategory(Intent.CATEGORY_LAUNCHER)

    private fun consumeOpenDeviceSetupIntent(incoming: Intent?): Boolean {
        if (incoming?.getBooleanExtra(EXTRA_OPEN_DEVICE_SETUP, false) != true) return false
        val token = incoming.getStringExtra(EXTRA_OPEN_DEVICE_SETUP_TOKEN)
        incoming.removeExtra(EXTRA_OPEN_DEVICE_SETUP)
        incoming.removeExtra(EXTRA_OPEN_DEVICE_SETUP_TOKEN)
        val authorized = DeviceSetupHandoffGate.consumeIfAuthorized(
            token = token,
            currentDeviceId = settings.deviceIdSync(),
            nowElapsedMs = SystemClock.elapsedRealtime(),
        )
        if (!authorized) {
            forceLegacyStatusView = false
            return false
        }
        forceLegacyStatusView = true
        return true
    }

    /**
     * True while the paired **status** screen is the one on display (set by [showStatus], cleared by
     * [showForm]). Both refresh paths check it, so neither can replace a half-typed pairing form.
     */
    @Volatile private var statusScreenShown = false
    @Volatile private var retryScreenShown = false

    /** True while the PIN page is drawn; see [showSetPin]. */
    private var pinPageShown = false
    private var welcomeCompleted = false
    private var activeGuidedStage: GuidedStage? = null
    private var guidedFirstRun = true
    private var forceChecklistView = false
    private var forceLegacyStatusView = false
    private var legacyStatusVisible = false
    private var restoredParentSettingsFromConfigChange = false
    /** The pairing was saved since this page came to the front: the parent who paired is still here. */
    private var pairedInThisVisit = false

    /**
     * True while a prompt this screen opened itself is on top. osra-security#143: setting it also stamps the
     * monotonic clock, because a return is only trusted for a bounded time (see [closeParentSettingsIfReturnIsStale]).
     */
    private var awaitingExternalSetupReturn = false
        set(value) {
            field = value
            if (value) {
                ownPromptOpenedAtElapsedMs = SystemClock.elapsedRealtime()
                ownPromptResultPending = false
            }
        }
    private var ownPromptOpenedAtElapsedMs = 0L

    /** osra-security#143: a prompt launched for a result (PIN, VPN consent, admin sheet) that has not answered yet. */
    private var ownPromptResultPending = false
    private val skippedPermissionSteps = mutableSetOf<OnboardingPolicy.Grant>()

    /**
     * Issue #1131 review: observes [AccessibilityMonitorService.runningState] only while an
     * ungranted Accessibility step or checklist is visible in the foreground, so returning from
     * Settings before Android finishes binding advances automatically when `onServiceConnected`
     * fires instead of stalling on a stale resume snapshot.
     */
    private val accessibilityBindObserver by lazy {
        AccessibilityBindObserver(
            runningState = com.familyshield.agent.services.AccessibilityMonitorService.runningState,
            isAccessibilityGranted = { grants.isGranted(OnboardingPolicy.Grant.ACCESSIBILITY) },
            onBoundWhileVisible = {
                commsCapture.onPermissionsChanged()
                onPermissionOrActionReturned()
            },
        )
    }

    private val guidedBackCallback: androidx.activity.OnBackPressedCallback =
        object : androidx.activity.OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                val rows = currentOnboardingRows()
                val hasRemainingStep = nextUngrantedPermissionStep(rows) != null
                when (SetupResumePolicy.backAction(activeGuidedStage, guidedFirstRun, hasRemainingStep, legacyStatusVisible)) {
                    BackAction.TO_PERMISSION_STEP -> {
                        forceChecklistView = false
                        showChecklist(rows, firstRun = guidedFirstRun)
                    }
                    BackAction.TO_PROTECTION_SETUP -> {
                        if (settings.isSignAndUploadAllowedSync()) showProtectionSetup() else showChecklist(rows, firstRun = true)
                    }
                    BackAction.TO_PARENT_SETTINGS -> backToParentSettings()
                    BackAction.TO_STATUS -> finishGuidedSetupAndShowStatus()
                    BackAction.SYSTEM_DEFAULT -> {
                        isEnabled = false
                        onBackPressedDispatcher.onBackPressed()
                        isEnabled = true
                    }
                }
            }
        }

    /**
     * Issue #471: the unlink runs in the agent, not here, so this screen used to keep showing the
     * paired state — "device admin: on", "web filter: connected" — until it was recreated, while the
     * phone was already unlinked.
     *
     * Two paths, because one is not enough:
     * - **while the screen is started** this receiver fires on the agent's [DeviceUnlinker.ACTION_UNLINKED];
     * - **on return from the background** [onResume] finds the phone unpaired and re-renders, because the
     *   receiver is unregistered in `onStop` and would have missed the broadcast entirely (#471 review).
     *
     * Registered for `started`, not `created`: a backgrounded screen does not need a live receiver, and
     * an unregistered one cannot leak.
     */
    private val unlinkedReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != DeviceUnlinker.ACTION_UNLINKED) return
            refreshRemovedNotice()
            lifecycleScope.launch {
                val decision = settings.classifyPairingState()
                if (showsPairedScreen() && resolvePairingUiRoute(decision) != PairingUiRoute.PAIRED_ACTIVE) {
                    routeNonActiveUi(decision)
                }
            }
        }
    }

    /** A screen that only makes sense while the phone is paired, so a removal replaces it. */
    private fun showsPairedScreen(): Boolean =
        statusScreenShown || retryScreenShown || activeGuidedStage == GuidedStage.SET_PIN

    /** Read inside the pairing page, so a removal that ends while the page is open shows without a redraw. */
    private val removedNotice = mutableStateOf<Pair<String, String>?>(null)

    /** ADR-0039 D1: calm unpaired notice when another OSRA Kids app is installed; no uninstall button. */
    private val duplicateAgentUnpairedNotice = mutableStateOf<String?>(null)

    private fun refreshDuplicateAgentUnpairedNotice() {
        val result = duplicateAgentDetector.detect()
        val selfPaired = settings.isManagedWhenAlreadyActiveSync()
        duplicateAgentUnpairedNotice.value =
            if (com.familyshield.agent.capabilities.DuplicateAgentPolicy.showUnpairedNotice(result, selfPaired)) {
                val installed = result as com.familyshield.agent.capabilities.DuplicateAgentPolicy.DetectionResult.Installed
                val resId = when (installed.trust) {
                    com.familyshield.agent.capabilities.DuplicateAgentPolicy.SiblingTrust.OUR_APP ->
                        R.string.duplicate_agent_unpaired_notice
                    com.familyshield.agent.capabilities.DuplicateAgentPolicy.SiblingTrust.UNVERIFIED ->
                        R.string.duplicate_agent_unpaired_notice_unverified
                }
                getString(resId)
            } else {
                null
            }
    }

    private fun refreshRemovedNotice() {
        lifecycleScope.launch {
            removedNotice.value = if (settings.removedFromFamily()) {
                getString(R.string.unlinked_title) to getString(R.string.unlinked_body)
            } else {
                null
            }
        }
    }

    override fun onStart() {
        super.onStart()
        closeParentSettingsIfReturnIsStale()
        refreshRemovedNotice()
        refreshDuplicateAgentUnpairedNotice()
        androidx.core.content.ContextCompat.registerReceiver(
            this,
            unlinkedReceiver,
            IntentFilter(DeviceUnlinker.ACTION_UNLINKED),
            androidx.core.content.ContextCompat.RECEIVER_NOT_EXPORTED,
        )
    }

    override fun onPause() {
        activityResumed = false
        stopChildHomeRefresh()
        accessibilityBindObserver.stop()
        super.onPause()
    }

    /**
     * osra-security#143: parent settings stays open behind a prompt this screen opened (`onStop` does not close
     * it), so the way back must be bounded on every path that can keep or redraw it, whatever order Android
     * runs the callbacks in. This runs first in `onStart` (Back, Recents, a full-screen prompt finishing), first
     * in `onResume` (a dialog-style prompt, which only pauses this screen) and first in every activity-result
     * callback (a result is delivered before `onResume` and may redraw the status screen itself). A return later
     * than [SetupResumePolicy.OWN_PROMPT_RETURN_WINDOW_MS] after the prompt was opened closes parent settings,
     * so whatever follows draws Child Home and the PIN is asked again. A PIN verified by that same result still
     * opens parent settings: the callback's action runs after this and the PIN is fresh.
     */
    private fun closeParentSettingsIfReturnIsStale() {
        if (!awaitingExternalSetupReturn || !legacyStatusVisible) return
        if (SetupResumePolicy.ownPromptReturnIsFresh(ownPromptOpenedAtElapsedMs, SystemClock.elapsedRealtime())) return
        DeviceSetupHandoffGate.clear()
        ParentSettingsConfigChangeCarry.clear()
        forceLegacyStatusView = false
        legacyStatusVisible = false
        restoredParentSettingsFromConfigChange = false
    }

    override fun onStop() {
        accessibilityBindObserver.stop()
        runCatching { unregisterReceiver(unlinkedReceiver) }
        if (!isChangingConfigurations) {
            // #1754: Clear any stale Re-pair inline error when leaving the app; fold/rotation keeps it visible.
            RepairHandoffCoordinator.clearFailed()
            pairedInThisVisit = false
        }
        if (!isChangingConfigurations && SetupResumePolicy.shouldResetToChildHomeOnBackground(
                paired = settings.isManagedWhenAlreadyActiveSync(),
                pinConfigured = resolvePinStatusOnce().guardsArmed,
                activeStage = activeGuidedStage,
                legacyStatusVisible = legacyStatusVisible,
                awaitingExternalSetupReturn = awaitingExternalSetupReturn,
            )
        ) {
            DeviceSetupHandoffGate.clear()
            ParentSettingsConfigChangeCarry.clear()
            forceLegacyStatusView = false
            legacyStatusVisible = false
            restoredParentSettingsFromConfigChange = false
            activeGuidedStage = GuidedStage.STATUS
        }
        super.onStop()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(KEY_WELCOME_COMPLETED, welcomeCompleted)
        activeGuidedStage?.let { outState.putString(KEY_GUIDED_STAGE, it.name) }
        outState.putBoolean(KEY_GUIDED_FIRST_RUN, guidedFirstRun)
        outState.putBoolean(KEY_FORCE_CHECKLIST_VIEW, forceChecklistView)
        // #1754: Preserve parent settings only across in-process configuration changes (fold/rotation),
        // never across backgrounding or process death (osra-security#143).
        if (isChangingConfigurations && legacyStatusVisible) {
            ParentSettingsConfigChangeCarry.arm(settings.deviceIdSync())
            outState.putBoolean(KEY_LEGACY_STATUS_VISIBLE, true)
        }
        if (isChangingConfigurations) outState.putBoolean(KEY_PAIRED_IN_THIS_VISIT, pairedInThisVisit)
        outState.putBoolean(KEY_AWAITING_EXTERNAL_RETURN, awaitingExternalSetupReturn)
        pendingGuideGrant?.let { outState.putString(KEY_PENDING_GUIDE_GRANT, it.name) }
        outState.putBoolean(KEY_ACCESSIBILITY_SETTINGS_OPENED, accessibilitySettingsOpened)
        if (skippedPermissionSteps.isNotEmpty()) {
            outState.putStringArrayList(KEY_SKIPPED_GRANTS, ArrayList(skippedPermissionSteps.map { it.name }))
        }
        disclosureAsked?.let { outState.putString(KEY_DISCLOSURE_ASKED, it.name) }
        outState.putBoolean(KEY_DISCLOSURE_WITHOUT_PAIRING, disclosureOpenedWithoutPairing)
        val review = scanFlow.state as? PairingScanFlow.State.Review
        if (review != null) outState.putString(KEY_SCANNED_QR, review.payload.encode())
        (formServer?.text?.toString() ?: composeServer.takeIf { it.isNotEmpty() })?.let {
            outState.putString(KEY_TYPED_SERVER, it)
        }
        (formCode?.text?.toString() ?: composeCode.takeIf { it.isNotEmpty() })?.let {
            outState.putString(KEY_TYPED_CODE, it)
        }
        (formName?.text?.toString() ?: composeName.takeIf { it.isNotEmpty() })?.let {
            outState.putString(KEY_TYPED_NAME, it)
        }
    }

    override fun onResume() {
        super.onResume()
        activityResumed = true
        settingsReturnWatch?.cancel()
        // osra-security#143 (Codex): a dialog-style prompt pauses this screen without stopping it, so `onStart`
        // never runs on the way back. The age of the return is checked here too, before the flag is consumed.
        closeParentSettingsIfReturnIsStale()
        // osra-security#143: a prompt launched for a result that resumes this screen without answering was not
        // returned from; it does not count.
        val returningFromExternalSetup = awaitingExternalSetupReturn && !ownPromptResultPending
        awaitingExternalSetupReturn = false
        ownPromptResultPending = false
        onNextResume?.let { action ->
            onNextResume = null
            action()
        }
        val restoredFromConfigChange = restoredParentSettingsFromConfigChange
        restoredParentSettingsFromConfigChange = false
        // Issue #229: a grant made in Settings (not through this screen) reaches the logger here.
        commsCapture.onPermissionsChanged()
        refreshDuplicateAgentUnpairedNotice()
        syncRecentsExclusion()
        lifecycleScope.launch {
            if (RepairHandoffCoordinator.recoverPendingIfNeeded(applicationContext, settings)) {
                activeGuidedStage = null
                skippedPermissionSteps.clear()
                showForm()
                return@launch
            }
            val route = resolvePairingUiRoute(settings.classifyPairingState())
            if (route == PairingUiRoute.PAIRED_ACTIVE) {
                val pinStatus = resolvePinStatusOnce()
                if (pinStatus == ParentPinStatus.UNVERIFIABLE) {
                    showTemporarilyUnavailableRetry()
                    return@launch
                }
                val pinConfigured = pinStatus == ParentPinStatus.SET
                startLocationServiceIfPermitted()
                val stage = activeGuidedStage
                if (activityResumed && !parentSettingsOnDisplay(pinStatus) && pinConfigured &&
                    (stage == null || stage == GuidedStage.STATUS)
                ) {
                    shownUpdate = ChildUpdateSchedule.showForegroundUpdate(this@PairingActivity, shownUpdate)
                } else {
                    ChildUpdateSchedule.resumePending(applicationContext)
                }
                val resumeAction = SetupResumePolicy.pairedResumeAction(
                    pinConfigured = pinConfigured,
                    activeStage = stage,
                    parentSettingsVisible = legacyStatusVisible,
                    returningFromOwnPrompt = returningFromExternalSetup,
                    restoredFromConfigChange = restoredFromConfigChange,
                )
                when (resumeAction) {
                    // #1705: the activity result ran first and opened parent settings (or a prompt was opened
                    // from it). Refresh that screen; rendering the STATUS stage here would replace it with
                    // Child Home, which is how a correct PIN used to land back on the child home.
                    PairedResumeAction.KEEP_PARENT_SETTINGS -> {
                        forceLegacyStatusView = true
                        showStatus()
                    }
                    PairedResumeAction.RENDER_STAGE -> {
                        val nextStage = SetupResumePolicy.resolvePairedStage(pinStatus, stage)
                        if (nextStage == null) showTemporarilyUnavailableRetry() else renderStage(nextStage)
                    }
                    PairedResumeAction.CONTINUE_SETUP -> onPermissionOrActionReturned()
                }
            } else if (route == PairingUiRoute.TEMPORARILY_UNAVAILABLE_RETRY) {
                showTemporarilyUnavailableRetry()
            } else if (route == PairingUiRoute.PAIRING_REQUIRED_RECONNECT) {
                if (statusScreenShown || activeGuidedStage != null) {
                    showForm(scanError = if (dataClearedDetected()) null else getString(R.string.pairing_secure_store_failed))
                }
            } else if (showsPairedScreen()) {
                // Issue #471 review: this is the return-from-background path. The receiver is
                // unregistered in onStop, so an unlink that happens while the child is in another app
                // used to leave this screen claiming admin and web filter until the activity was
                // recreated. Only the status screen is replaced: a half-typed pairing form stays.
                showForm()
            } else if (
                activeGuidedStage == GuidedStage.PERMISSION_STEP ||
                activeGuidedStage == GuidedStage.CHECKLIST ||
                activeGuidedStage == GuidedStage.STALE_KNOX_ADMIN
            ) {
                // Issue #1174: re-read live grants on every resume during pre-pair onboarding so the
                // progress count is never stale and setup advances to pairing as soon as ready.
                onPermissionOrActionReturned()
            }
        }
    }

    private fun onPermissionOrActionReturned(staleKnox: Boolean = false) {
        lifecycleScope.launch {
            val decision = settings.classifyPairingState()
            when (resolvePairingUiRoute(decision)) {
                PairingUiRoute.PAIRED_ACTIVE -> Unit
                PairingUiRoute.TEMPORARILY_UNAVAILABLE_RETRY -> {
                    showTemporarilyUnavailableRetry()
                    return@launch
                }
                PairingUiRoute.PAIRING_REQUIRED_RECONNECT -> {
                    showForm(scanError = if (dataClearedDetected()) null else getString(R.string.pairing_secure_store_failed))
                    return@launch
                }
                PairingUiRoute.UNPAIRED -> {
                    if (staleKnox) {
                        showStaleKnoxAdmin()
                        return@launch
                    }
                    welcomeCompleted = true
                    renderUnpairedStage()
                    return@launch
                }
            }
            val rows = currentOnboardingRows()
            val pinStatus = resolvePinStatusOnce()
            val next = SetupResumePolicy.stageAfterPermissionReturn(
                pinStatus = pinStatus,
                currentStage = activeGuidedStage,
                isAdminActive = deviceAdmin.isAdminActive(),
                staleKnox = staleKnox,
                canComplete = OnboardingPolicy.canComplete(rows),
                forceChecklist = forceChecklistView,
            )
            if (next == null) {
                showTemporarilyUnavailableRetry()
                return@launch
            }
            // #1725: a prompt opened from parent settings (VPN consent, admin sheet, location) reports back
            // here. The STATUS stage would draw Child Home over the settings the parent has already unlocked.
            if (next == GuidedStage.STATUS && parentSettingsOnDisplay(pinStatus)) refreshStatusScreen(pinStatus) else renderStage(next)
        }
    }

    /** #1725: uses the already-resolved [pinStatus] snapshot. */
    private fun parentSettingsOnDisplay(pinStatus: ParentPinStatus): Boolean =
        SetupResumePolicy.statusRefreshKeepsParentSettings(
            pinConfigured = pinStatus == ParentPinStatus.SET,
            activeStage = activeGuidedStage,
            parentSettingsVisible = legacyStatusVisible,
        )

    /** #1725: read at the moment of a standalone redraw; `onStop` and a refused PIN have closed parent settings by then. */
    private fun parentSettingsOnDisplay(): Boolean = parentSettingsOnDisplay(resolvePinStatusOnce())

    /**
     * #1725: redraws the paired status screen without changing which one is on display. Parent settings stays
     * parent settings; anything else gets what `showStatus()` always drew (Child Home). A redraw never opens
     * parent settings, it only stops closing it.
     */
    private fun refreshStatusScreen(pinStatus: ParentPinStatus? = null) {
        val keeps = if (pinStatus != null) parentSettingsOnDisplay(pinStatus) else parentSettingsOnDisplay()
        if (keeps) forceLegacyStatusView = true
        showStatus()
    }

    private fun renderUnpairedStage(
        prefillServer: String = "",
        prefillCode: String = "",
        prefillName: String = "",
        scanned: PairQrPayload? = null,
        hasTypedOrScanned: Boolean = scanned != null ||
            prefillServer.isNotEmpty() || prefillCode.isNotEmpty() || prefillName.isNotEmpty(),
    ) {
        val rows = currentOnboardingRows()
        when (
            FirstRunOrderPolicy.resolveUnpairedStage(
                welcomeCompleted = welcomeCompleted,
                requiredGrantsReady = OnboardingPolicy.canComplete(rows),
                forceChecklist = forceChecklistView,
                hasTypedOrScannedPairing = hasTypedOrScanned,
                c05Enabled = ChildUxFlags.c05FirstRunEnabled,
            )
        ) {
            PrePairStage.PRE_PAIR_PERMISSIONS -> {
                forceChecklistView = false
                showChecklist(rows, firstRun = true)
            }
            PrePairStage.PRE_PAIR_CHECKLIST -> {
                forceChecklistView = true
                showChecklist(rows, firstRun = true)
            }
            PrePairStage.PAIRING_FORM -> showForm(prefillServer, prefillCode, prefillName, scanned = scanned)
            else -> showWelcome(prefillServer, prefillCode, prefillName, scanned = scanned)
        }
    }

    private fun renderStage(stage: GuidedStage) {
        when (stage) {
            GuidedStage.SET_PIN -> showSetPin()
            GuidedStage.PROTECTION_SETUP -> showProtectionSetup()
            GuidedStage.STALE_KNOX_ADMIN -> showStaleKnoxAdmin()
            GuidedStage.PERMISSION_STEP -> {
                forceChecklistView = false
                val rows = currentOnboardingRows()
                if (!OnboardingPolicy.canComplete(rows)) showChecklist(rows, firstRun = guidedFirstRun) else showComplete()
            }
            GuidedStage.CHECKLIST -> {
                forceChecklistView = true
                val rows = currentOnboardingRows()
                showChecklist(rows, firstRun = guidedFirstRun)
            }
            GuidedStage.COMPLETE -> showComplete()
            GuidedStage.STATUS -> finishGuidedSetupAndShowStatus()
            GuidedStage.PROTECTION_OFF -> showProtectionOff()
        }
    }

    /**
     * Back from the checklist that the parent opened from parent settings. [legacyStatusVisible] is still true only
     * while that visit lasts: leaving the app, a late return and a refused PIN all clear it, and then Back leads to
     * Child Home as before. So this never opens parent settings without the PIN.
     */
    private fun backToParentSettings() {
        activeGuidedStage = GuidedStage.STATUS
        forceChecklistView = false
        forceLegacyStatusView = true
        showStatus()
    }

    private fun finishGuidedSetupAndShowStatus() {
        SetupCompletionStore.markFinalPageFinished(this, settings.deviceIdSync())
        activeGuidedStage = GuidedStage.STATUS
        forceChecklistView = false
        forceLegacyStatusView = false
        legacyStatusVisible = false
        restoredParentSettingsFromConfigChange = false
        showStatus()
    }

    // ---- states ----

    private fun buildTransparencyCard(): TransparencyCardCopy = TransparencyCardCopy(
        title = getString(R.string.c05_checks_title),
        badge = getString(R.string.c05_checks_badge),
        items = listOf(
            TransparencyItemCopy(
                title = getString(R.string.c05_checks_screen_time_title),
                subtitle = getString(R.string.c05_checks_screen_time_subtitle),
            ),
            TransparencyItemCopy(
                title = getString(R.string.c05_checks_location_title),
                subtitle = getString(R.string.c05_checks_location_subtitle),
            ),
            TransparencyItemCopy(
                title = getString(R.string.c05_checks_messages_title),
                subtitle = getString(R.string.c05_checks_messages_subtitle),
            ),
            TransparencyItemCopy(
                title = getString(R.string.c05_checks_searches_title),
                subtitle = getString(R.string.c05_checks_searches_subtitle),
            ),
        ),
    )

    private fun showWelcome(
        prefillServer: String = "",
        prefillCode: String = "",
        prefillName: String = "",
        scanned: PairQrPayload? = null,
    ) {
        statusScreenShown = false
        activeGuidedStage = null
        // #1725: an unpaired screen is not parent settings; a later status redraw must not read a stale flag.
        legacyStatusVisible = false
        RepairHandoffCoordinator.acknowledgeTerminalState()
        skippedPermissionSteps.clear()
        syncRecentsExclusion()
        val brand = getString(R.string.brand_header)
        val c05 = ChildUxFlags.c05FirstRunEnabled
        refreshDuplicateAgentUnpairedNotice()
        replaceWithCompose {
            OnboardingWelcomeScreen(
                copy = WelcomeCopy(
                    brandLabel = brand,
                    title = getString(R.string.setup_welcome_title),
                    body = getString(R.string.setup_welcome_body),
                    start = getString(R.string.setup_welcome_start),
                    stage = if (c05) SetupStage.CHILD_PHONE else null,
                    duplicateAgentNotice = duplicateAgentUnpairedNotice.value,
                    transparencyCard = if (c05) buildTransparencyCard() else null,
                    roadmapCard = if (c05) {
                        RoadmapCardCopy(
                            heading = getString(R.string.c05_roadmap_heading),
                            lines = listOf(
                                getString(R.string.c05_roadmap_step_1),
                                getString(R.string.c05_roadmap_step_2),
                                getString(R.string.c05_roadmap_step_3),
                            ),
                        )
                    } else {
                        null
                    },
                    footerHint = if (c05) getString(R.string.c05_welcome_footer_hint) else null,
                ),
                onStart = {
                    welcomeCompleted = true
                    renderUnpairedStage(
                        prefillServer = prefillServer,
                        prefillCode = prefillCode,
                        prefillName = prefillName,
                        scanned = scanned,
                    )
                },
            )
        }
    }

    private fun showLoading() {
        val brand = getString(R.string.brand_header)
        replaceWithCompose {
            OnboardingLoadingScreen(
                brandLabel = brand,
                title = getString(R.string.pair_title),
            )
        }
    }

    /** Routes confirmed non-active UI states without ever clearing stores on S2/S4. */
    private fun routeNonActiveUi(decision: PairingDecision) {
        when (resolvePairingUiRoute(decision)) {
            PairingUiRoute.UNPAIRED -> showForm()
            PairingUiRoute.PAIRING_REQUIRED_RECONNECT ->
                showForm(scanError = if (dataClearedDetected()) null else getString(R.string.pairing_secure_store_failed))
            PairingUiRoute.TEMPORARILY_UNAVAILABLE_RETRY -> showTemporarilyUnavailableRetry()
            PairingUiRoute.PAIRED_ACTIVE -> Unit
        }
    }

    /** Single-read three-way PIN status check. */
    private fun resolvePinStatusOnce(deviceId: String? = settings.deviceIdSync()): ParentPinStatus =
        pinStore.resolveStatus(
            deviceId = deviceId,
            setupCompletedOnce = SetupCompletionStore.isCompletedForDevice(this, deviceId),
        )

    /** Decision 1A / C8 / P1: S2/S4/UNVERIFIABLE retry surface — zero writes, never opens pairing form or PIN setup. */
    private fun showTemporarilyUnavailableRetry() {
        statusScreenShown = false
        activeGuidedStage = null
        legacyStatusVisible = false
        syncRecentsExclusion()
        val pinUnverifiable = settings.isManagedWhenAlreadyActiveSync() &&
            resolvePinStatusOnce() == ParentPinStatus.UNVERIFIABLE
        val titleRes = if (pinUnverifiable) R.string.pin_gate_unverifiable_title else R.string.pair_title
        val progress = ProgressBar(this).apply { visibility = View.GONE }
        replaceWith {
            val scroll = android.widget.ScrollView(this@PairingActivity).apply {
                isFillViewport = true
                clipToPadding = false
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.MATCH_PARENT,
                )
            }
            val content = LinearLayout(this@PairingActivity).apply {
                orientation = LinearLayout.VERTICAL
                layoutParams = android.widget.FrameLayout.LayoutParams(
                    android.widget.FrameLayout.LayoutParams.MATCH_PARENT,
                    android.widget.FrameLayout.LayoutParams.WRAP_CONTENT,
                )
                addView(label(getString(titleRes)).apply { textDirection = View.TEXT_DIRECTION_LOCALE })
                addView(label(getString(R.string.setup_retry_temporarily_unavailable)).apply { textDirection = View.TEXT_DIRECTION_LOCALE })
                addView(
                    Button(this@PairingActivity).apply {
                        text = getString(R.string.sos_retry)
                        setOnClickListener {
                            // The parent sees that the tap did something, also when the answer stays the same.
                            isEnabled = false
                            progress.visibility = View.VISIBLE
                            lifecycleScope.launch {
                                delay(RETRY_FEEDBACK_MS)
                                isEnabled = true
                                progress.visibility = View.GONE
                                val decision = settings.classifyPairingState()
                                when (resolvePairingUiRoute(decision)) {
                                    PairingUiRoute.PAIRED_ACTIVE -> {
                                        val pinStatus = resolvePinStatusOnce()
                                        val nextStage = SetupResumePolicy.resolvePairedStage(pinStatus, activeGuidedStage)
                                        if (nextStage == null) {
                                            showTemporarilyUnavailableRetry()
                                            return@launch
                                        }
                                        startLocationServiceIfPermitted()
                                        renderStage(nextStage)
                                    }
                                    PairingUiRoute.TEMPORARILY_UNAVAILABLE_RETRY -> showTemporarilyUnavailableRetry()
                                    PairingUiRoute.PAIRING_REQUIRED_RECONNECT,
                                    PairingUiRoute.UNPAIRED,
                                    -> routeNonActiveUi(decision)
                                }
                            }
                        }
                    },
                )
                addView(
                    Button(this@PairingActivity).apply {
                        text = getString(R.string.c01_call_parent)
                        setOnClickListener { openParentDialer() }
                    },
                )
                addView(
                    Button(this@PairingActivity).apply {
                        text = getString(R.string.lock_emergency_call)
                        setOnClickListener { openDialer() }
                    },
                )
                addView(progress)
                addView(label(getString(R.string.c02_emergency_note)).apply { textDirection = View.TEXT_DIRECTION_LOCALE })
            }
            scroll.addView(content)
            addView(scroll)
        }
        retryScreenShown = true
        // re-apply root's idempotent SystemBarPadding listener
        // (derived from fixed base `pad`, so repeated insets never compound).
        androidx.core.view.ViewCompat.requestApplyInsets(root)
    }

    /**
     * The typed form, unchanged for a manual entry. The optional [scanned] payload fills the server
     * and code fields, disables them (the QR is authoritative) and adds the review card whose
     * "Confirm and pair" is the only action that posts. [scanError] explains a refused scan or a
     * denied camera; the form underneath stays usable either way.
     */
    private fun showForm(
        prefillServer: String = "",
        prefillCode: String = "",
        prefillName: String = "",
        scanned: PairQrPayload? = null,
        scanError: String? = null,
    ) {
        statusScreenShown = false
        activeGuidedStage = null
        // #1725: an unpaired screen is not parent settings; a later status redraw must not read a stale flag.
        legacyStatusVisible = false
        RepairHandoffCoordinator.acknowledgeTerminalState()
        skippedPermissionSteps.clear()
        syncRecentsExclusion()
        refreshRemovedNotice()
        refreshDuplicateAgentUnpairedNotice()
        if (ChildUxFlags.c05FirstRunEnabled) {
            formServer = null
            formCode = null
            formName = null
            showC05PairingStep(
                prefillServer = prefillServer,
                prefillCode = prefillCode,
                prefillName = prefillName,
                scanned = scanned,
                scanError = scanError,
            )
            return
        }
        composeServer = ""
        composeCode = ""
        composeName = ""
        replaceWith {
            addView(label(getString(R.string.pair_title)))
            addView(label(getString(R.string.pair_intro)))
            // Issue #81: tell whoever holds the phone why it is unpaired; the parent's Allow card says it too.
            if (dataClearedDetected()) {
                addView(label(getString(R.string.wipe_detected_notice)).apply { setTextColor(0xFFB00020.toInt()) })
            }
            duplicateAgentUnpairedNotice.value?.let { notice ->
                addView(label(notice).apply { textDirection = View.TEXT_DIRECTION_LOCALE })
            }

            if (scanError != null) {
                addView(
                    label(scanError).apply {
                        setTextColor(0xFFB00020.toInt())
                        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
                    },
                )
            }
            if (scanned != null) {
                addView(label(getString(R.string.pair_scanned_title)).apply { setTextColor(0xFF2E7D32.toInt()) })
                addView(label(getString(R.string.pair_scanned_server, scanned.apiBaseUrl)))
                addView(label(getString(R.string.pair_scanned_code, scanned.maskedCode())))
                addView(
                    label(getString(R.string.pair_scanned_check)),
                )
            }

            // G4: a scanned code wins, then the build's own server, then what the tester typed. A locked
            // field is never empty — `PairingServerFieldPolicy` owns that rule and its rows.
            val serverField = PairingServerFieldPolicy.field(
                scannedUrl = scanned?.apiBaseUrl,
                builtInUrl = com.familyshield.agent.BuildConfig.API_BASE,
                typed = prefillServer,
            )
            val server = editText(serverField.value, InputType.TYPE_TEXT_VARIATION_URI).apply {
                hint = getString(R.string.pair_server_hint)
                isEnabled = serverField.editable
            }
            val code = editText(scanned?.code ?: prefillCode, InputType.TYPE_CLASS_NUMBER).apply {
                Digits.acceptIn(this, InputType.TYPE_CLASS_NUMBER, maxLength = 6)
                hint = getString(R.string.pair_code_hint)
                isEnabled = PairingServerFieldPolicy.codeEditable(serverField)
            }
            val name = editText(prefillName, InputType.TYPE_TEXT_FLAG_CAP_WORDS).apply { hint = getString(R.string.pair_name_hint) }
            formServer = server
            formCode = code
            formName = name
            val error = label("").apply {
                setTextColor(0xFFB00020.toInt())
                visibility = View.GONE
            }
            val pairButton = Button(this@PairingActivity).apply {
                text = getString(if (scanned == null) R.string.pair_button else R.string.pair_confirm_button)
            }
            val progress = ProgressBar(this@PairingActivity).apply { visibility = View.GONE }
            val scanButton = Button(this@PairingActivity).apply {
                text = getString(R.string.pair_scan_button)
                contentDescription = getString(R.string.pair_scan_description)
            }
            scanButton.setOnClickListener { startScan() }

            pairButton.setOnClickListener {
                if (scanned == null) {
                    startPair(server.text.toString(), code.text.toString(), name.text.toString(), pairButton, progress, error)
                } else {
                    // Roadmap 3.2: a QR must not pair silently. confirm() is the review state's only
                    // exit to a request, and it returns null if the screen no longer holds a scan.
                    val request = scanFlow.confirm(name.text.toString())
                    if (request == null) {
                        error.text = getString(R.string.pair_error_rescan)
                        error.visibility = View.VISIBLE
                    } else {
                        startPair(request.serverUrl, request.code, request.deviceName, pairButton, progress, error)
                    }
                }
            }

            addView(labeled(getString(R.string.pair_server_label), server))
            addView(labeled(getString(R.string.pair_code_label), code))
            addView(labeled(getString(R.string.pair_name_label), name))
            addView(pairButton)
            addView(progress)
            addView(scanButton)
            if (scanned != null) {
                addView(
                    Button(this@PairingActivity).apply {
                        text = getString(R.string.pair_cancel)
                        setOnClickListener {
                            scanFlow.cancel()
                            showForm()
                        }
                    },
                )
            }
            addView(error)
        }
    }

    /**
     * C-05 (#1208 B1): Step 2 of 3 pairing hand-off rendered inside the Compose C-05 step scaffold.
     * Server URL and device name are preset and hidden; the existing QR scanner (`PairQrScanActivity`)
     * stays wired with Roadmap 3.2's explicit review-and-confirm gate.
     */
    private fun showC05PairingStep(
        prefillServer: String = "",
        prefillCode: String = "",
        prefillName: String = "",
        scanned: PairQrPayload? = null,
        scanError: String? = null,
    ) {
        val brand = getString(R.string.brand_header)
        val serverField = PairingServerFieldPolicy.field(
            scannedUrl = scanned?.apiBaseUrl,
            builtInUrl = com.familyshield.agent.BuildConfig.API_BASE,
            typed = prefillServer,
        )
        val serverMode = PairingServerFieldPolicy.c05ServerMode(
            field = serverField,
            isDebug = com.familyshield.agent.BuildConfig.DEBUG,
        )
        val presetServer = serverField.value
        val presetName = prefillName.trim()
        composeServer = presetServer
        composeCode = scanned?.code ?: prefillCode
        composeName = presetName

        val reviewCopy = scanned?.let {
            ScannedPairingReviewCopy(
                title = getString(R.string.pair_scanned_title),
                codeLine = getString(R.string.pair_scanned_code, it.maskedCode()),
                checkLine = getString(R.string.pair_scanned_check),
                confirmButton = getString(R.string.pair_confirm_button),
                cancelButton = getString(R.string.pair_cancel),
            )
        }
        val copy = PairingStepCopy(
            brandLabel = brand,
            stage = SetupStage.CHILD_PHONE,
            title = getString(R.string.c05_pair_title),
            codeLabel = getString(R.string.c05_pair_code_label),
            codeHint = getString(R.string.c05_pair_code_hint),
            connectButton = getString(R.string.c05_pair_connect),
            scanQrButton = getString(R.string.c05_pair_scan_qr),
            wipeNotice = if (dataClearedDetected()) getString(R.string.wipe_detected_notice) else null,
            scannedReview = reviewCopy,
            serverLabel = if (serverMode == PairingServerFieldPolicy.C05ServerMode.EDITABLE_FIELD) {
                getString(R.string.pair_server_label)
            } else {
                null
            },
            serverHint = if (serverMode == PairingServerFieldPolicy.C05ServerMode.EDITABLE_FIELD) {
                getString(R.string.pair_server_hint)
            } else {
                null
            },
            serverGuidance = if (serverMode == PairingServerFieldPolicy.C05ServerMode.REQUIRE_QR_SCAN) {
                getString(R.string.c05_pair_scan_qr_required)
            } else {
                null
            },
        )

        replaceWithCompose {
            var serverUrl by remember(scanned, prefillServer) { mutableStateOf(presetServer) }
            var code by remember(scanned, prefillCode) { mutableStateOf(scanned?.code ?: prefillCode) }
            var isConnecting by remember { mutableStateOf(false) }
            var waitingMessage by remember { mutableStateOf<String?>(null) }
            var errorMessage by remember(scanError) { mutableStateOf(scanError) }

            OnboardingPairingStepScreen(
                copy = copy.copy(
                    removedNotice = removedNotice.value,
                    duplicateAgentNotice = duplicateAgentUnpairedNotice.value,
                ),
                code = code,
                onCodeChange = { updated ->
                    code = updated
                    composeCode = updated
                    if (errorMessage != null) errorMessage = null
                },
                serverUrl = serverUrl,
                onServerChange = if (serverMode == PairingServerFieldPolicy.C05ServerMode.EDITABLE_FIELD) {
                    { updated ->
                        serverUrl = updated
                        composeServer = updated
                        if (errorMessage != null) errorMessage = null
                    }
                } else {
                    null
                },
                onConnect = {
                    val targetServer: String
                    val targetCode: String
                    val targetName: String
                    if (scanned != null) {
                        val request = scanFlow.confirm(presetName)
                        if (request == null) {
                            errorMessage = getString(R.string.pair_error_rescan)
                            return@OnboardingPairingStepScreen
                        }
                        targetServer = request.serverUrl
                        targetCode = request.code
                        targetName = request.deviceName
                    } else if (serverMode == PairingServerFieldPolicy.C05ServerMode.REQUIRE_QR_SCAN) {
                        errorMessage = getString(R.string.c05_pair_scan_qr_required)
                        return@OnboardingPairingStepScreen
                    } else {
                        targetServer = if (serverMode == PairingServerFieldPolicy.C05ServerMode.EDITABLE_FIELD) {
                            serverUrl
                        } else {
                            presetServer
                        }
                        targetCode = code
                        targetName = presetName
                    }
                    executePair(
                        enteredServer = targetServer,
                        enteredCode = targetCode,
                        deviceName = targetName,
                        onBusyChanged = { busy -> isConnecting = busy },
                        onWaiting = { msg -> waitingMessage = msg },
                        onError = { msg ->
                            waitingMessage = null
                            errorMessage = msg
                        },
                    )
                },
                onScanQr = { startScan() },
                onCancelScan = if (scanned != null) {
                    {
                        scanFlow.cancel()
                        showForm()
                    }
                } else {
                    null
                },
                isConnecting = isConnecting,
                waitingMessage = waitingMessage,
                errorMessage = errorMessage,
            )
        }
    }

    private fun startScan() {
        scanFlow.cancel()
        runCatching { scanLauncher.launch(Intent(this, PairQrScanActivity::class.java)) }
            .onFailure {
                showForm(
                    formServer?.text?.toString() ?: composeServer,
                    formCode?.text?.toString() ?: composeCode,
                    formName?.text?.toString() ?: composeName,
                    scanError = getString(R.string.pair_no_camera),
                )
            }
    }

    /** The one pairing path: typed code and scanned code both end here, with the same validation. */
    private fun startPair(
        enteredServer: String,
        enteredCode: String,
        deviceName: String,
        pairButton: Button,
        progress: ProgressBar,
        error: TextView,
    ) {
        executePair(
            enteredServer = enteredServer,
            enteredCode = enteredCode,
            deviceName = deviceName,
            onBusyChanged = { busy ->
                pairButton.isEnabled = !busy
                progress.visibility = if (busy) View.VISIBLE else View.GONE
            },
            onWaiting = { msg ->
                error.setTextColor(0xFF444444.toInt())
                error.text = msg
                error.visibility = View.VISIBLE
            },
            onError = { msg ->
                error.setTextColor(0xFFB00020.toInt())
                if (msg == null) {
                    error.visibility = View.GONE
                } else {
                    error.text = msg
                    error.visibility = View.VISIBLE
                }
            },
        )
    }

    private fun executePair(
        enteredServer: String,
        enteredCode: String,
        deviceName: String,
        onBusyChanged: (Boolean) -> Unit,
        onWaiting: (String) -> Unit,
        onError: (String?) -> Unit,
    ) {
        val serverUrl = enteredServer.trim()
        if (serverUrl.isBlank()) {
            onError(getString(R.string.pair_error_server))
            return
        }
        val code = Digits.normalize(enteredCode.trim())
        if (!code.matches(Regex("\\d{6}"))) {
            onError(getString(R.string.pair_error_code))
            return
        }
        onBusyChanged(true)
        onError(null)
        val name = deviceName.trim()
        lifecycleScope.launch {
            val entryDecision = settings.classifyPairingState()
            if (!PairingClassifier.canStartSave(entryDecision)) {
                onBusyChanged(false)
                if (resolvePairingUiRoute(entryDecision) == PairingUiRoute.TEMPORARILY_UNAVAILABLE_RETRY) {
                    showTemporarilyUnavailableRetry()
                } else {
                    showStatus()
                }
                return@launch
            }
            val result = runCatching {
                lateinit var pairing: PairingResult
                val saved = com.familyshield.agent.security.AlertPairing.of(this@PairingActivity).during({ settings.deviceId() }) {
                    pairing = claim(serverUrl, code, name) {
                        // Plan 2.7: the code is claimed; nothing is paired until the parent taps Allow.
                        onWaiting(getString(R.string.pair_waiting))
                    }
                    settings.savePairing(pairing.baseUrl, pairing.token, pairing.deviceId, pairing.childId, pairing.hmacSecret)
                }
                pairing to saved
            }
            onBusyChanged(false)
            onError(null)
            result.onSuccess { (pairing, saved) ->
                if (saved) {
                    com.familyshield.agent.network.UnlinkedNotice.cancel(this@PairingActivity)
                    pairedInThisVisit = lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED)
                    val pinStatus = resolvePinStatusOnce(pairing.deviceId)
                    val rows = currentOnboardingRows()
                    if (pinStatus == ParentPinStatus.SET && OnboardingPolicy.canComplete(rows)) {
                        SetupCompletionStore.markCompleted(this@PairingActivity, pairing.deviceId)
                    }
                    startAgent()
                    // ADR-0010: offer on-phone PIN setup ONLY when
                    // PIN absence is positively confirmed (CONFIRMED_ABSENT); UNVERIFIABLE stays on
                    // non-destructive Retry (replacement PIN after reconnect belongs in Parent app).
                    when (pinStatus) {
                        ParentPinStatus.SET -> showProtectionSetup()
                        ParentPinStatus.CONFIRMED_ABSENT -> showSetPin()
                        ParentPinStatus.UNVERIFIABLE -> showTemporarilyUnavailableRetry()
                    }
                } else {
                    // osra-security#8 F2 follow-up: the secure store could not persist the pairing, so nothing
                    // was started and nothing is cached as paired. The form already names the state above.
                    onError(getString(R.string.pairing_secure_store_failed))
                }
            }.onFailure { e ->
                onError(userMessage(e))
            }
        }
    }

    /** ADR-0010 step 1: the parent chooses the PIN (4–8 digits, not a weak one). */
    private fun showSetPin() {
        if (resolvePinStatusOnce() == ParentPinStatus.UNVERIFIABLE) {
            showTemporarilyUnavailableRetry()
            return
        }
        // Coming back to an open PIN page keeps it, with what the parent has typed.
        if (pinPageShown) return
        statusScreenShown = false
        activeGuidedStage = GuidedStage.SET_PIN
        guidedFirstRun = true
        replaceWithCompose {
            SetupPinScreen(
                copy = SetupPinCopy(
                    brandLabel = getString(R.string.brand_header),
                    title = getString(R.string.pair_pin_title),
                    body = getString(R.string.pair_pin_body),
                    pinLabel = getString(R.string.pair_pin_label),
                    repeatLabel = getString(R.string.pair_pin_repeat),
                    hint = getString(R.string.pair_pin_hint),
                    saveButton = getString(R.string.pair_pin_save),
                ),
                maxLength = ParentPin.MAX_LENGTH,
                onSave = ::saveNewPin,
            )
        }
        pinPageShown = true
    }

    /** Saves the PIN and moves on, or returns why it was refused. */
    private fun saveNewPin(typed: String, repeated: String): String? {
        val p = Digits.normalize(typed)
        val reason = when (ParentPin.validationReason(p)) {
            ParentPin.ValidationReason.TOO_SHORT -> getString(
                R.string.pin_error_too_short,
                OnboardingPolicy.formatWesternInt(ParentPin.MIN_LENGTH),
            )
            ParentPin.ValidationReason.TOO_LONG -> getString(
                R.string.pin_error_too_long,
                OnboardingPolicy.formatWesternInt(ParentPin.MAX_LENGTH),
            )
            ParentPin.ValidationReason.DIGITS_ONLY -> getString(R.string.pin_error_digits_only)
            ParentPin.ValidationReason.ALL_SAME_DIGIT -> getString(R.string.pin_error_same_digit)
            ParentPin.ValidationReason.WEAK_PIN -> getString(R.string.pin_error_weak)
            null -> if (p != Digits.normalize(repeated)) getString(R.string.pair_pin_mismatch) else null
        }
        if (reason != null) return reason
        val deviceId = settings.deviceIdSync()
        val tellParents = !pairedInThisVisit
        val note = if (tellParents) ParentPinSetReport.prepare(this@PairingActivity, deviceId) else null
        val result = if (tellParents && note == null) {
            ParentPinStore.SetFirstResult.WRITE_FAILED
        } else {
            pinStore.setFirst(p, deviceId, SetupCompletionStore.isCompletedForDevice(this@PairingActivity, deviceId))
        }
        if (result != ParentPinStore.SetFirstResult.SAVED && tellParents) {
            ParentPinSetReport.discard(this@PairingActivity)
        }
        if (result == ParentPinStore.SetFirstResult.UNREADABLE) {
            showTemporarilyUnavailableRetry()
            return null
        }
        if (result == ParentPinStore.SetFirstResult.WRITE_FAILED) {
            return getString(R.string.pairing_secure_store_failed)
        }
        if (result == ParentPinStore.SetFirstResult.ALREADY_SET) {
            requirePin(TamperGuardActivity.REASON_ALREADY_SET) { showProtectionSetup() }
            return null
        }
        note?.let { ParentPinSetReport.saved(this@PairingActivity, it) }
        if (OnboardingPolicy.canComplete(currentOnboardingRows())) {
            SetupCompletionStore.markCompleted(this, settings.deviceIdSync())
        }
        showProtectionSetup()
        return null
    }

    /** ADR-0010 step 2: activate Device Admin (uninstall needs the PIN from then on; remote lock works). */
    private fun showProtectionSetup() {
        statusScreenShown = false
        activeGuidedStage = GuidedStage.PROTECTION_SETUP
        guidedFirstRun = true
        if (deviceAdmin.isAdminActive()) {
            deviceAdmin.applyUninstallProtection()
            showComplete()
            return
        }
        replaceWithCompose {
            SetupProtectScreen(
                copy = SetupProtectCopy(
                    brandLabel = getString(R.string.brand_header),
                    title = getString(R.string.setup_protect_title),
                    paragraphs = listOf(getString(R.string.setup_protect_body)),
                    primaryButton = getString(R.string.setup_activate_admin),
                ),
                onPrimary = { launchAdminSheet() },
            )
        }
    }

    /**
     * The specific dead end from #181/#186: Samsung's Knox registry still lists us although AOSP says
     * no admin, so the sheet's Activate is refused and closes. The app cannot clear another layer's
     * registry entry; it can only name the state and open the screen that goes through Knox.
     */
    private fun showStaleKnoxAdmin() {
        statusScreenShown = false
        activeGuidedStage = GuidedStage.STALE_KNOX_ADMIN
        val message = AdminEnrolmentMessages.resForOutcome(EnrolmentOutcome.STALE_KNOX_ADMIN) ?: return
        replaceWithCompose {
            SetupProtectScreen(
                copy = SetupProtectCopy(
                    brandLabel = getString(R.string.brand_header),
                    title = getString(message.titleRes),
                    paragraphs = listOf(getString(message.bodyRes), getString(message.recoveryRes)),
                    primaryButton = getString(message.actionRes),
                    secondaryButtons = listOf(
                        getString(R.string.setup_try_activate_again),
                        getString(R.string.setup_continue_without),
                    ),
                    isProblem = true,
                ),
                onPrimary = { openDeviceAdminSettings() },
                onSecondary = { index ->
                    when (index) {
                        0 -> launchAdminSheet()
                        else -> if (settings.isSignAndUploadAllowedSync()) showComplete() else showForm()
                    }
                },
            )
        }
    }

    private fun openDeviceAdminSettings() {
        awaitingExternalSetupReturn = true
        // The direct action is not in the public SDK constant list (it is a Settings intent string);
        // fall back to Security, from which Device admin apps is one tap away.
        try {
            startActivity(Intent("android.settings.DEVICE_ADMIN_SETTINGS"))
        } catch (e: ActivityNotFoundException) {
            runCatching { startActivity(Intent(Settings.ACTION_SECURITY_SETTINGS)) }
                .onFailure { android.util.Log.w("PairingActivity", "no device-admin settings screen", it) }
        }
    }

    /**
     * Issue #81 and osra-security#8 F2 follow-up: an unpaired phone whose OSRA data was cleared while admin stayed
     * active, or whose encrypted store failed closed, is recognised here and flags the next claim and the form notice.
     */
    private fun dataClearedDetected(): Boolean =
        // osra-security#8 F2 follow-up: a fail-closed store is a wipe signature too, whatever the admin tier.
        settings.secureStoreUnreadable() ||
            WipeDetector.dataCleared(
                adminActive = deviceAdmin.isAdminActive(),
                paired = false,
                pinConfigured = pinStore.isConfigured(),
                // #1289: setup grants admin in step 1 and pairs in step 2, so this install's own grant is not a wipe.
                setupAdminGranted = settings.setupAdminGrantedSync(),
            )

    /** Runs [action] only after the parent PIN is verified on the guard screen; no PIN yet → runs at once. */
    private fun requirePin(reason: String, action: () -> Unit) {
        requirePinWithStatus(reason) { _ -> action() }
    }

    /**
     * Same gate as [requirePin], passing `pinVerified = true` ONLY when the parent PIN was verified
     * by [TamperGuardActivity] (`RESULT_OK`), and `false` on the no-PIN path.
     */
    private fun requirePinWithStatus(reason: String, action: (pinVerified: Boolean) -> Unit) {
        when (resolvePinStatusOnce()) {
            ParentPinStatus.CONFIRMED_ABSENT -> { action(false); return }
            ParentPinStatus.UNVERIFIABLE -> { showTemporarilyUnavailableRetry(); return }
            ParentPinStatus.SET -> Unit
        }
        pendingGuardedAction = { action(true) }
        awaitingExternalSetupReturn = true
        ownPromptResultPending = true
        guardLauncher.launch(Intent(this, TamperGuardActivity::class.java).putExtra(TamperGuardActivity.EXTRA_REASON, reason))
    }

    private fun showComplete() {
        val rows = currentOnboardingRows()
        if (!OnboardingPolicy.canComplete(rows)) { showChecklist(rows, firstRun = guidedFirstRun); return }
        if (settings.isSignAndUploadAllowedSync()) {
            SetupCompletionStore.markCompleted(this, settings.deviceIdSync())
            SetupCompletionStore.markFinalPagePending(this, settings.deviceIdSync())
        }
        syncRecentsExclusion()
        statusScreenShown = false
        legacyStatusVisible = false
        activeGuidedStage = GuidedStage.COMPLETE
        if (ChildUxFlags.c05FirstRunEnabled) {
            val cached = rules.cachedRules()
            renderC05Agreement(rows, cached)
            if (cached == null) {
                lifecycleScope.launch {
                    val disk = rules.currentRules()
                    if (disk != null && activeGuidedStage == GuidedStage.COMPLETE) {
                        renderC05Agreement(rows, disk)
                    }
                }
            }
            return
        }
        replaceWith {
            addView(label(getString(R.string.setup_complete_title)))
            addView(label(progressLine(rows)).apply { setTextColor(0xFF2E7D32.toInt()) })
            addView(label(getString(R.string.setup_complete_body)))
            for (row in rows.filter { !it.granted }) addGrantRow(this, row) // the recommended ones still open
            // ADR-0021 B3: the Play artefact has no call-log/SMS permissions, so the invite and the button
            // exist only where the capability does; the notice below says what this build cannot capture.
            if (BuildConfig.CAPTURE_CALL_SMS) {
                addView(
                    label(getString(FullSetupTexts.callSmsInvite)),
                )
                addView(
                    Button(this@PairingActivity).apply {
                        text = getString(FullSetupTexts.callSmsButton)
                        setOnClickListener { launchCommsPermissions() }
                    },
                )
            }
            OnboardingPolicy.captureNoticeRes(BuildConfig.CAPTURE_NOTIFICATIONS, BuildConfig.CAPTURE_CALL_SMS)?.let {
                addView(label(getString(it)).apply { setTextColor(0xFF616161.toInt()) })
            }
            addView(
                Button(this@PairingActivity).apply {
                    text = getString(R.string.setup_open_status)
                    setOnClickListener { finishGuidedSetupAndShowStatus() }
                },
            )
        }
    }

    /**
     * Plan 1.6: the guided checklist. Every grant is a row with its reason, the OEM hint when there is
     * one, and a button that opens exactly the screen that grants it; the rows are re-asked of the OS
     * on every resume, so coming back from Settings without granting leaves the row red. Pairing is
     * not "complete" (and the status screen says so) until the required rows are green.
     */
    private fun showChecklist(rows: List<OnboardingPolicy.Row>, firstRun: Boolean) {
        statusScreenShown = false
        guidedFirstRun = firstRun
        // #442: after Not now to app information the whole list opens, where its row can ask again. As a skipped step
        // it would stay behind the other missing grants.
        val askAgainFromList = !firstRun && AppInfoSharing.choice(this) == AppInfoSharing.Choice.DECLINED
        val nextStep = if (forceChecklistView || askAgainFromList) null else nextUngrantedPermissionStep(rows)
        if (nextStep != null) {
            showPermissionStep(rows, nextStep, firstRun)
            return
        }
        activeGuidedStage = GuidedStage.CHECKLIST
        forceChecklistView = false
        val brand = getString(R.string.brand_header)
        val copy = ChecklistCopy(
            brandLabel = brand,
            title = getString(
                if (firstRun) R.string.setup_checklist_first_title else R.string.setup_checklist_title,
            ),
            progressLine = progressLine(rows),
            canComplete = OnboardingPolicy.canComplete(rows),
            intro = if (firstRun) getString(R.string.setup_checklist_intro) else null,
            rows = rows.map { row ->
                val g = row.grant
                val c05 = ChildUxFlags.c05FirstRunEnabled
                val overlayPart2 = g == OnboardingPolicy.Grant.OVERLAY &&
                    !row.granted &&
                    MiuiBackgroundPopupPolicy.isPart2BackgroundPopup(this)
                val precise = asksForPreciseLocation(row)
                ChecklistRowUi(
                    title = when {
                        overlayPart2 -> getString(R.string.overlay_part2_title)
                        c05 -> getString(g.c05TitleRes)
                        else -> getString(g.titleRes)
                    },
                    whyOneSentence = when {
                        overlayPart2 -> getString(R.string.overlay_part2_why)
                        precise -> getString(R.string.location_approximate_why)
                        c05 -> getString(g.c05WhyRes)
                        else -> getString(g.whyRes)
                    },
                    granted = row.granted,
                    required = row.required,
                    optionalBadge = when {
                        overlayPart2 -> getString(R.string.overlay_part2_badge)
                        !row.required -> getString(R.string.setup_recommended)
                        else -> null
                    },
                    listHint = listHint(g),
                    oemHint = OnboardingPolicy.oemHintRes(g, Build.MANUFACTURER)?.let { getString(it) },
                    grantLabel = when {
                        overlayPart2 -> getString(R.string.overlay_part2_button)
                        precise -> getString(R.string.location_action_precise)
                        c05 -> getString(g.c05ButtonRes)
                        else -> getString(R.string.setup_grant_button, getString(g.titleRes))
                    },
                    // Only the step has "Keep approximate location" and the parent's battery confirmation on Xiaomi
                    // (#1636), so the list leads there.
                    onGrant = {
                        val opensStep = MiuiAutostartPolicy.listRowOpensStep(row, precise) { MiuiAutostartPolicy.evaluateForDevice(this) }
                        if (opensStep) showPermissionStep(rows, row, firstRun) else requestGrant(g)
                    },
                )
            },
            footerLabel = when {
                !firstRun -> getString(R.string.setup_back)
                OnboardingPolicy.canComplete(rows) -> getString(
                    if (settings.isSignAndUploadAllowedSync()) R.string.setup_done else R.string.c05_continue_to_pairing,
                )
                else -> null
            },
            onFooterClick = when {
                !firstRun -> { { if (legacyStatusVisible) backToParentSettings() else finishGuidedSetupAndShowStatus() } }
                OnboardingPolicy.canComplete(rows) -> {
                    { if (settings.isSignAndUploadAllowedSync()) showComplete() else showForm() }
                }
                else -> null
            },
        )
        replaceWithCompose {
            OnboardingChecklistScreen(copy = copy)
        }
        if (rows.any { it.grant == OnboardingPolicy.Grant.ACCESSIBILITY && !it.granted }) {
            accessibilityBindObserver.arm(lifecycleScope, lifecycle)
        }
    }

    private fun nextUngrantedPermissionStep(rows: List<OnboardingPolicy.Row>): OnboardingPolicy.Row? =
        rows.firstOrNull { !it.granted && it.required && it.grant !in skippedPermissionSteps }
            ?: rows.firstOrNull { !it.granted && it.grant !in skippedPermissionSteps }

    private fun showPermissionStep(
        rows: List<OnboardingPolicy.Row>,
        row: OnboardingPolicy.Row,
        firstRun: Boolean,
    ) {
        statusScreenShown = false
        guidedFirstRun = firstRun
        activeGuidedStage = GuidedStage.PERMISSION_STEP
        val g = row.grant
        val brand = getString(R.string.brand_header)
        val restrictedGuide = if (
            g == OnboardingPolicy.Grant.ACCESSIBILITY &&
            !row.granted &&
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = Build.VERSION.SDK_INT,
                installerPackageName = RestrictedSettingsPolicy.installerPackageName(this),
                isPlayBuild = !BuildConfig.CAPTURE_NOTIFICATIONS,
                accessRestrictedSettingsMode = RestrictedSettingsPolicy.readAccessRestrictedSettingsMode(this),
                packageSource = RestrictedSettingsPolicy.installPackageSource(this),
                accessibilityReturnedUngranted = accessibilitySettingsOpened,
            )
        ) {
            val serviceLabel = RestrictedSettingsPolicy.isolateServiceLabel(
                getString(R.string.accessibility_service_label),
            )
            RestrictedSettingsGuideCopy(
                steps = listOf(
                    getString(FullSetupTexts.restrictedStep1, serviceLabel),
                    getString(FullSetupTexts.restrictedStep2),
                    getString(FullSetupTexts.restrictedStep3, serviceLabel),
                ),
                openAppInfoButton = getString(FullSetupTexts.restrictedOpenAppInfo),
                waitingLine = getString(FullSetupTexts.restrictedWaiting, serviceLabel),
            )
        } else {
            null
        }
        val c05 = ChildUxFlags.c05FirstRunEnabled
        val overlayPart2 = g == OnboardingPolicy.Grant.OVERLAY &&
            !row.granted &&
            MiuiBackgroundPopupPolicy.isPart2BackgroundPopup(this)
        val precise = asksForPreciseLocation(row)
        val showMiuiConfirm = g == OnboardingPolicy.Grant.OVERLAY &&
            !row.granted &&
            MiuiBackgroundPopupPolicy.needsParentConfirmation(this)
        val miuiBatteryEval = if (g == OnboardingPolicy.Grant.BATTERY && !row.granted) {
            MiuiAutostartPolicy.evaluateForDevice(this)
        } else {
            null
        }
        val miuiBatteryUiPhase = miuiBatteryEval?.let {
            MiuiAutostartPolicy.uiPhase(Build.MANUFACTURER, it)
        } ?: BatteryStepUiPhase.PRIMARY
        val showMiuiAutostartConfirm = (miuiBatteryEval?.shouldOfferConfirmation == true) ||
            (g == OnboardingPolicy.Grant.ACCESSIBILITY && !row.granted && MiuiAccessibilityRecoveryPolicy.needsUnreadableAutostartConfirm(this))
        val promoteMiuiBatteryConfirm = miuiBatteryEval != null &&
            MiuiAutostartPolicy.shouldPromoteConfirmButton(miuiBatteryEval)
        // #1287 finding 3 & #1540: once part 1 (AOSP overlay) is granted on MIUI, name part 2
        // ("Background pop-ups") and, if the OS still reads the switch as off, say why.
        val miuiStillOff = overlayPart2 &&
            MiuiBackgroundPopupPolicy.currentState(this) == MiuiPopupState.DENIED
        // On a Xiaomi phone without the maker's own battery screen the second part opens Android's list, which has no
        // "No restrictions". The page then keeps the usual words, and the hint names the list's.
        val listHint = listHint(g)
        val miuiSaverNext = miuiBatteryUiPhase == BatteryStepUiPhase.MIUI_BATTERY_SAVER_NEXT && listHint == null
        val copy = PermissionStepCopy(
            brandLabel = brand,
            progressLine = progressLine(rows),
            title = when {
                overlayPart2 -> getString(R.string.overlay_part2_title)
                miuiSaverNext ->
                    getString(R.string.miui_battery_saver_title)
                c05 -> getString(g.c05TitleRes)
                else -> getString(g.titleRes)
            },
            whyOneSentence = when {
                overlayPart2 -> getString(R.string.overlay_part2_why)
                miuiSaverNext ->
                    getString(R.string.miui_battery_saver_why)
                miuiBatteryUiPhase == BatteryStepUiPhase.MIUI_CONFIRM_DONE ->
                    getString(R.string.miui_battery_confirm_why)
                precise -> getString(R.string.location_approximate_why)
                c05 -> getString(g.c05WhyRes)
                else -> getString(g.whyRes)
            },
            grantButton = when {
                overlayPart2 -> getString(R.string.overlay_part2_button)
                miuiBatteryUiPhase == BatteryStepUiPhase.MIUI_BATTERY_SAVER_NEXT ->
                    getString(R.string.miui_battery_saver_button)
                miuiBatteryUiPhase == BatteryStepUiPhase.MIUI_CONFIRM_DONE ->
                    getString(R.string.miui_battery_reopen_button)
                precise -> getString(R.string.location_action_precise)
                c05 -> getString(g.c05ButtonRes)
                else -> getString(R.string.setup_grant_button, getString(g.titleRes))
            },
            optionalBadge = when {
                overlayPart2 -> getString(R.string.overlay_part2_badge)
                miuiBatteryUiPhase == BatteryStepUiPhase.MIUI_BATTERY_SAVER_NEXT ->
                    getString(R.string.miui_battery_part2_badge)
                !row.required -> getString(R.string.setup_recommended)
                else -> null
            },
            listHint = listHint,
            oemHint = OnboardingPolicy.oemHintRes(g, Build.MANUFACTURER)?.let { getString(it) },
            restrictedSettingsGuide = restrictedGuide,
            confirmHint = when {
                showMiuiConfirm -> getString(R.string.miui_popup_confirm_hint)
                g == OnboardingPolicy.Grant.BATTERY && showMiuiAutostartConfirm -> getString(R.string.miui_autostart_confirm_hint)
                else -> null
            },
            confirmButton = when {
                showMiuiConfirm -> getString(R.string.miui_popup_confirm_button)
                showMiuiAutostartConfirm -> getString(R.string.miui_autostart_confirm_button)
                else -> null
            },
            confirmAsPrimary = promoteMiuiBatteryConfirm,
            stillOffWarning = if (miuiStillOff) getString(R.string.miui_popup_off) else null,
            skipLabel = when {
                precise -> getString(R.string.location_approximate_keep)
                g == OnboardingPolicy.Grant.NOTIFICATIONS -> getString(R.string.disclosure_not_now)
                !row.required -> getString(R.string.setup_skip)
                else -> null
            },
            checklistLabel = getString(R.string.setup_checklist_button),
            stage = when {
                !firstRun -> null
                settings.isSignAndUploadAllowedSync() -> SetupStage.FINISH
                else -> SetupStage.CHILD_PHONE
            },
            // The Full test builds play a whole guide instead. Usage access has none: OSRA's own page about app
            // information comes next there (#442), not the one with the switch.
            nextPageSwitch = if (
                !BuildConfig.PERMISSION_GUIDE_ENABLED && !row.granted && !overlayPart2 && g == OnboardingPolicy.Grant.OVERLAY
            ) {
                getString(R.string.setup_next_page_switch)
            } else {
                null
            },
            appName = getString(R.string.app_name),
        )
        replaceWithCompose {
            OnboardingPermissionStepScreen(
                copy = copy,
                onGrant = { requestGrant(g) },
                onOpenAppInfo = if (restrictedGuide != null) {
                    {
                        awaitingExternalSetupReturn = true
                        runCatching { openSettingsPage(grants.appInfoIntent()) }
                    }
                } else {
                    null
                },
                onConfirm = when {
                    showMiuiConfirm -> {
                        {
                            requirePin(TamperGuardActivity.REASON_SETTINGS) {
                                MiuiBackgroundPopupPolicy.confirmByParent(this@PairingActivity)
                                onPermissionOrActionReturned()
                            }
                        }
                    }
                    showMiuiAutostartConfirm -> {
                        {
                            // #1636: the pairing can change while the PIN is asked; then it is not known for whom.
                            val asked = xiaomiConfirmedFor()
                            requirePin(TamperGuardActivity.REASON_SETTINGS) {
                                MiuiAutostartPolicy.confirmByParent(
                                    this@PairingActivity,
                                    confirmedFor = asked.takeIf { it == xiaomiConfirmedFor() },
                                )
                                onPermissionOrActionReturned()
                            }
                        }
                    }
                    else -> null
                },
                onSkip = if (precise && !ApproximateLocation.isSwitchedOff(this@PairingActivity)) {
                    {
                        ApproximateLocation.keep(this@PairingActivity)
                        onPermissionOrActionReturned()
                    }
                } else if (g == OnboardingPolicy.Grant.NOTIFICATIONS) {
                    {
                        NotificationQuestion.markAnswered(this@PairingActivity)
                        // Later, from the list, the row is no longer required and would come up again as the next step.
                        skippedPermissionSteps.add(g)
                        onPermissionOrActionReturned()
                    }
                } else if (!row.required) {
                    {
                        skippedPermissionSteps.add(g)
                        val remaining = nextUngrantedPermissionStep(rows)
                        if (remaining != null) showPermissionStep(rows, remaining, firstRun)
                        else if (!settings.isSignAndUploadAllowedSync()) {
                            if (OnboardingPolicy.canComplete(rows)) showForm() else showChecklist(rows, firstRun)
                        }
                        else if (firstRun) showComplete()
                        else finishGuidedSetupAndShowStatus()
                    }
                } else null,
                onOpenChecklist = {
                    forceChecklistView = true
                    showChecklist(rows, firstRun)
                },
            )
        }
        if (g == OnboardingPolicy.Grant.ACCESSIBILITY && !row.granted) {
            accessibilityBindObserver.arm(lifecycleScope, lifecycle)
        }
    }

    /** Plays the permission guide first when allowed (Full staging), then always [triggerGrant]. */
    private fun requestGrant(g: OnboardingPolicy.Grant) {
        val substep = PermissionGuideGate.guideSubstep(
            grant = g.name,
            overlayPhase = if (g == OnboardingPolicy.Grant.OVERLAY) {
                MiuiBackgroundPopupPolicy.overlayPhaseForDevice(this)
            } else {
                OverlayStepPhase.PRIMARY_OVERLAY
            },
        )
        if (PermissionGuideGate.shouldShow(
                enabled = BuildConfig.PERMISSION_GUIDE_ENABLED,
                sdk = Build.VERSION.SDK_INT,
                grant = g.name,
                alreadyShown = PermissionGuideGate.alreadyShown(this, g.name, substep),
            )
        ) {
            val guide = Intent().setClassName(packageName, PermissionGuideGate.ACTIVITY_CLASS)
                .putExtra(PermissionGuideGate.EXTRA_GRANT, g.name)
                .apply { if (substep != null) putExtra(PermissionGuideGate.EXTRA_SUBSTEP, substep) }
            if (packageManager.resolveActivity(guide, 0) != null) {
                PermissionGuideGate.markShown(this, g.name, substep)
                pendingGuideGrant = g
                awaitingExternalSetupReturn = true
                if (runCatching { guideLauncher.launch(guide) }.isSuccess) return
                awaitingExternalSetupReturn = false
                pendingGuideGrant = null
            }
        }
        triggerGrant(g)
    }

    /** #442: what Agree opens. Called only with a topic the person has just agreed to. */
    private fun openAfterAgreement(topic: DisclosureTopic) {
        when (topic) {
            DisclosureTopic.ACCESSIBILITY -> {
                watchForReturn(OnboardingPolicy.Grant.ACCESSIBILITY)
                grants.fixIntent(OnboardingPolicy.Grant.ACCESSIBILITY)?.let(::launchAccessibilitySettings)
            }
            DisclosureTopic.APP_INFO -> {
                val noPairing = hasNoPairing()
                if (!AppInfoSharing.answerCounts(disclosureOpenedWithoutPairing, noPairing)) {
                    onPermissionOrActionReturned()
                    return
                }
                AppInfoSharing.agree(this, minutesToday = rules.totalMinutesUsedToday(), beforePairing = noPairing)
                sendAppInfoState()
                if (grants.isGranted(OnboardingPolicy.Grant.USAGE_ACCESS)) {
                    onPermissionOrActionReturned()
                } else {
                    grants.fixIntent(OnboardingPolicy.Grant.USAGE_ACCESS)?.let { intent ->
                        watchForReturn(OnboardingPolicy.Grant.USAGE_ACCESS)
                        launchUsageAccessSettings(intent)
                    }
                }
            }
            DisclosureTopic.LOCATION -> {
                val hasAny = ContextCompat.checkSelfPermission(this, android.Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
                    ContextCompat.checkSelfPermission(this, android.Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
                if (hasAny && !grants.isGranted(OnboardingPolicy.Grant.LOCATION)) launchBackgroundLocationPermission()
                else requestLocationPermission()
            }
            // #1981: no route asks for this topic yet. The listener part adds the route and what Agree does.
            DisclosureTopic.MESSAGE_PREVIEWS -> Unit
            DisclosureTopic.WEB_FILTER -> {
                val prepare = android.net.VpnService.prepare(this)
                if (prepare != null) launchVpnConsent(prepare) else {
                    com.familyshield.agent.vpn.VpnState.setEnabled(this, true)
                    com.familyshield.agent.vpn.FilterVpnService.start(this)
                    onPermissionOrActionReturned()
                    // The tunnel needs a moment to come up; redraw parent settings so its row says connected.
                    if (parentSettingsOnDisplay()) {
                        lifecycleScope.launch { kotlinx.coroutines.delay(800); if (settings.isSignAndUploadAllowed()) refreshStatusScreen() }
                    }
                }
            }
        }
    }

    private fun triggerGrant(g: OnboardingPolicy.Grant) {
        DisclosureTopic.forGrant(g)?.let { topic ->
            requestDisclosure(topic)
            return
        }
        when (g) {
            OnboardingPolicy.Grant.DEVICE_ADMIN -> launchAdminSheet()
            OnboardingPolicy.Grant.NOTIFICATIONS -> requestNotifications()
            OnboardingPolicy.Grant.BATTERY -> {
                watchForReturn(g)
                awaitingExternalSetupReturn = true
                val plan = grants.planBatteryLaunch()
                val primaryLaunched = runCatching { openSettingsPage(plan.primaryIntent) }.isSuccess
                if (MiuiAutostartPolicy.shouldRecordBatterySaverOpened(
                        manufacturer = Build.MANUFACTURER,
                        step = plan.evaluation.nextStep,
                        launchedMiuiOemScreen = plan.isMiuiOemBatteryScreen && primaryLaunched,
                        launchSucceeded = primaryLaunched,
                    )
                ) {
                    MiuiAutostartPolicy.recordBatterySaverOpened(this, plan.miuiOemBatteryComponent)
                } else if (!primaryLaunched && plan.fallbackIntent != null) {
                    if (plan.isMiuiOemBatteryScreen) MiuiAutostartPolicy.batterySaverScreenDidNotOpen(this)
                    runCatching { openSettingsPage(plan.fallbackIntent) }
                }
            }
            else -> grants.fixIntent(g)?.let { intent ->
                watchForReturn(g)
                awaitingExternalSetupReturn = true
                runCatching { openSettingsPage(intent) }
            }
        }
    }

    /** Every Settings page of the setup opens here. See [SettingsReturnPolicy.startsSettingsAfresh]. */
    private fun openSettingsPage(intent: Intent) {
        if (SettingsReturnPolicy.startsSettingsAfresh(paired = settings.isManagedWhenAlreadyActiveSync(), action = intent.action)) {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
        }
        startActivity(intent)
    }

    private var settingsReturnWatch: kotlinx.coroutines.Job? = null
    private var usageDirectTried = false

    /** First run: brings OSRA Kids back once [g] is on. See [SettingsReturnPolicy]; stopped by the next resume. */
    private fun watchForReturn(g: OnboardingPolicy.Grant) {
        settingsReturnWatch?.cancel()
        // The overlay step has a second half on Xiaomi; coming back after the first one shows it.
        val isOn = {
            when (g) {
                OnboardingPolicy.Grant.OVERLAY -> Settings.canDrawOverlays(this)
                OnboardingPolicy.Grant.BATTERY -> grants.batteryIgnoringOptimizations()
                else -> grants.isGranted(g)
            }
        }
        val watch = SettingsReturnPolicy.shouldWatch(
            g,
            paired = settings.isManagedWhenAlreadyActiveSync(),
            alreadyGranted = isOn(),
            manufacturer = Build.MANUFACTURER,
            brand = Build.BRAND,
        )
        if (!watch) return
        settingsReturnWatch = lifecycleScope.launch {
            val until = SystemClock.elapsedRealtime() + SettingsReturnPolicy.WATCH_MS
            while (SystemClock.elapsedRealtime() < until) {
                kotlinx.coroutines.delay(SettingsReturnPolicy.POLL_MS)
                if (activityResumed || !isOn()) continue
                runCatching {
                    startActivity(
                        Intent(this@PairingActivity, PairingActivity::class.java).addFlags(
                            Intent.FLAG_ACTIVITY_NEW_TASK or
                                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                                Intent.FLAG_ACTIVITY_SINGLE_TOP,
                        ),
                    )
                }.onFailure { android.util.Log.w("PairingActivity", "could not return from Settings", it) }
                return@launch
            }
        }
    }

    /** Opens "Usage access" at OSRA Kids where the phone can, else (or if that page is missing) at the list. */
    private fun launchUsageAccessSettings(list: Intent) {
        awaitingExternalSetupReturn = true
        val direct = SettingsReturnPolicy.opensUsageAccessDirectly(
            sdkInt = Build.VERSION.SDK_INT,
            manufacturer = Build.MANUFACTURER,
            brand = Build.BRAND,
            guideEnabled = BuildConfig.PERMISSION_GUIDE_ENABLED,
            directTriedBefore = usageDirectTried,
        )
        if (direct) {
            usageDirectTried = true
            val own = Intent(list).setData(android.net.Uri.fromParts("package", packageName, null))
            if (runCatching { openSettingsPage(own) }.isSuccess) return
        }
        runCatching { openSettingsPage(list) }
    }

    /**
     * #1421 & #1578: Shared launcher for both the onboarding Accessibility step and the paired
     * status screen's "Open accessibility settings" button so a refused details intent falls back
     * to the general Accessibility list, logs failures, and shows guidance if both fail.
     */
    private fun launchAccessibilitySettings(intent: Intent) {
        awaitingExternalSetupReturn = true
        val outcome = AccessibilitySettingsIntent.launchWithFallback(
            primary = intent,
            fallback = AccessibilitySettingsIntent.fallbackAction(intent.action.orEmpty())?.let { action ->
                Intent(action).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            },
            launch = ::openSettingsPage,
        )
        outcome.primaryFailure?.let {
            android.util.Log.w("PairingActivity", "primary accessibility settings launch failed", it)
        }
        outcome.fallbackFailure?.let {
            android.util.Log.w("PairingActivity", "general accessibility settings launch failed", it)
        }
        if (outcome.launched) accessibilitySettingsOpened = true
        if (!outcome.launched) {
            android.widget.Toast.makeText(
                this,
                R.string.setup_accessibility_settings_unavailable,
                android.widget.Toast.LENGTH_LONG,
            ).show()
        }
    }

    private fun listHint(g: OnboardingPolicy.Grant): String? =
        if (g != OnboardingPolicy.Grant.BATTERY) null
        else OnboardingPolicy.batteryListHintRes(grants.batteryButtonOpensList(), Build.MANUFACTURER)?.let { getString(it) }

    private fun addGrantRow(container: LinearLayout, row: OnboardingPolicy.Row) {
        val g = row.grant
        val mark = if (row.granted) "✓" else if (row.required) "⚠️" else "○"
        val suffix = if (row.required) "" else " " + getString(R.string.setup_recommended)
        container.addView(
            label("$mark ${getString(g.titleRes)}$suffix").apply {
                setTextColor(if (row.granted) 0xFF2E7D32.toInt() else if (row.required) 0xFFB00020.toInt() else 0xFF616161.toInt())
            },
        )
        if (row.granted) return
        container.addView(label(getString(g.whyRes)))
        listHint(g)?.let { container.addView(label(it)) }
        OnboardingPolicy.oemHintRes(g, Build.MANUFACTURER)?.let { container.addView(label(getString(it))) }
        val button = Button(this).apply {
            text = getString(R.string.setup_grant_button, getString(g.titleRes))
            setOnClickListener { requestGrant(g) }
        }
        container.addView(button)
    }

    /**
     * Plan 1.4: the web filter (DNS sinkhole) needs the one-time OS VPN consent. The row shows the
     * state (consent missing / connected / disconnected) and offers the consent dialog or a reconnect.
     */
    private fun webFilterLine(): ParentSettingsLine {
        if (android.net.VpnService.prepare(this) != null) {
            return ParentSettingsLine(
                text = getString(R.string.setup_web_filter_missing),
                tone = ParentSettingsTone.ALERT,
                actionLabel = getString(R.string.setup_web_filter_setup),
                onAction = { requestDisclosure(DisclosureTopic.WEB_FILTER) },
            )
        }
        if (!com.familyshield.agent.vpn.VpnState.isEnabled(this)) {
            com.familyshield.agent.vpn.VpnState.setEnabled(this, true)
        }
        if (com.familyshield.agent.vpn.VpnState.isEstablished(this)) {
            return ParentSettingsLine(getString(R.string.setup_web_filter_connected), ParentSettingsTone.OK)
        }
        return ParentSettingsLine(
            text = getString(R.string.setup_web_filter_disconnected),
            tone = ParentSettingsTone.ALERT,
            actionLabel = getString(R.string.setup_web_filter_reconnect),
            onAction = { requestDisclosure(DisclosureTopic.WEB_FILTER) },
        )
    }

    private fun showStatus() {
        // ADR-0010 §2 (#440 Flip4 follow-up): single-read three-way PIN gate.
        when (SetupResumePolicy.pairedScreen(resolvePinStatusOnce())) {
            PairedScreen.SET_PIN -> {
                statusScreenShown = false
                showSetPin()
                return
            }
            PairedScreen.UNVERIFIABLE_RETRY -> {
                statusScreenShown = false
                showTemporarilyUnavailableRetry()
                return
            }
            PairedScreen.STATUS -> Unit
        }
        activeGuidedStage = GuidedStage.STATUS
        statusScreenShown = true
        syncRecentsExclusion()
        val forceLegacy = forceLegacyStatusView
        forceLegacyStatusView = false
        legacyStatusVisible = forceLegacy || !com.familyshield.agent.ui.theme.ChildUxFlags.c01ChildHomeEnabled
        lifecycleScope.launch {
            val hasFine = ContextCompat.checkSelfPermission(this@PairingActivity, android.Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
            val hasCoarse = ContextCompat.checkSelfPermission(this@PairingActivity, android.Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
            val hasLocation = hasFine || hasCoarse

            if (hasLocation) {
                startLocationServiceIfPermitted()
            }

            val isRunning = LocationService.isServiceRunning
            // Issue #221 D3: a while-in-use grant can start the foreground service but cannot be
            // started from the background, so the tick belongs only to the "allow all the time"
            // state. LocationStartPolicy already owns that judgement; the line comes from it.
            val hasBackground = ContextCompat.checkSelfPermission(
                this@PairingActivity,
                android.Manifest.permission.ACCESS_BACKGROUND_LOCATION,
            ) == PackageManager.PERMISSION_GRANTED
            // Issue #221 (D1 follow-up): a grant change reaches the server now, not at the next
            // 15-minute telemetry tick, so a Locate sent seconds after "Allow all the time" is
            // delivered instead of refused. No-op when nothing changed.
            try {
                dagger.hilt.android.EntryPointAccessors.fromApplication(
                    applicationContext,
                    com.familyshield.agent.di.WorkerEntryPoint::class.java,
                ).usageReporter().reportLocationGrantIfChanged()
                // ADR-0034 A2: the same seam for the capability report — a grant a parent has just fixed
                // reaches the server now, and a resume with nothing changed sends nothing.
                dagger.hilt.android.EntryPointAccessors.fromApplication(
                    applicationContext,
                    com.familyshield.agent.di.WorkerEntryPoint::class.java,
                ).usageReporter().reportCapabilitiesIfChanged()
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                android.util.Log.w("PairingActivity", "location grant report failed", e)
            }

            // The reports above can take a while; a page opened in the meantime stays.
            if (activeGuidedStage != GuidedStage.STATUS) return@launch

            if (!forceLegacy && com.familyshield.agent.ui.theme.ChildUxFlags.c01ChildHomeEnabled) {
                legacyStatusVisible = false
                val initialCopy = buildChildHomeCopy()
                childHomeCopyState.value = initialCopy
                startChildHomeRefresh()
                replaceWithCompose(tabBar = true) {
                    com.familyshield.agent.ui.home.ChildHomeScreen(
                        copy = childHomeCopyState.value ?: initialCopy,
                        onCallParent = ::openParentDialer,
                        onRequestMoreTime = { minutes -> sendChildHomeTimeRequest(minutes) },
                        onSendSos = {
                            runCatching {
                                startActivity(
                                    Intent(this@PairingActivity, com.familyshield.agent.sos.SosActivity::class.java)
                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                                )
                            }
                        },
                        onOpenDeviceSetup = {
                            // #1647 Item A: the setup/status screen is only reachable behind the parent PIN.
                            requirePin(TamperGuardActivity.REASON_PARENT_SETTINGS) {
                                stopChildHomeRefresh()
                                forceLegacyStatusView = true
                                showStatus()
                            }
                        },
                        onFinishSetup = {
                            if (!openBatteryWayOut()) requirePin(TamperGuardActivity.REASON_PARENT_SETTINGS) {
                                stopChildHomeRefresh()
                                guidedFirstRun = false
                                val rows = currentOnboardingRows()
                                if (OnboardingPolicy.canComplete(rows)) {
                                    showComplete()
                                } else {
                                    showChecklist(rows, firstRun = false)
                                    askAppInfoAfterPin()
                                }
                            }
                        },
                        onInstallUpdate = {
                            ChildUpdateSchedule.launchReadyUpdate(this@PairingActivity)
                        },
                        requestSendState = childHomeSendState.value,
                    )
                    if (callParentChoices.isNotEmpty()) {
                        CallParentChooser(
                            title = stringResource(R.string.c01_call_parent),
                            closeLabel = stringResource(R.string.c01_close),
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
                            closeLabel = stringResource(R.string.c01_close),
                            onDismiss = { showNoParentNumberDialog = false },
                        )
                    }
                }
                return@launch
            }
            stopChildHomeRefresh()
            legacyStatusVisible = true

            val locationStatus = LocationStatusPolicy.classify(
                hasFineLocation = hasFine,
                hasCoarseLocation = hasCoarse,
                hasBackgroundLocation = hasBackground,
                apiLevel = Build.VERSION.SDK_INT,
                serviceRunning = isRunning,
            )
            showParentSettings(locationStatus)
        }
    }

    /** The page behind the parent PIN. Only [showStatus] draws it. */
    private fun showParentSettings(locationStatus: LocationStatus) {
        val rows = currentOnboardingRows()
        val missing = OnboardingPolicy.missingRequired(rows)
        val openChecklist = { showChecklist(currentOnboardingRows(), firstRun = false) }
        val lines = buildList {
            duplicateAgentLine()?.let { add(it) }
            add(
                ParentSettingsLine(
                    text = if (missing.isEmpty()) {
                        stepsLine(rows)
                    } else {
                        stepsLine(rows) + "\n" + getString(
                            R.string.status_missing,
                            missing.joinToString(getString(R.string.list_separator)) { getString(it.titleRes) },
                        )
                    },
                    tone = if (missing.isEmpty()) ParentSettingsTone.OK else ParentSettingsTone.ALERT,
                    actionLabel = getString(R.string.status_open_accessibility)
                        .takeUnless { grants.isGranted(OnboardingPolicy.Grant.ACCESSIBILITY) },
                    onAction = { requestDisclosure(DisclosureTopic.ACCESSIBILITY) },
                ),
            )
            addAll(protectionLines())
            add(
                ParentSettingsLine(
                    text = getString(LocationStatusPolicy.lineRes(locationStatus)),
                    tone = when (locationStatus) {
                        LocationStatus.ACTIVE -> ParentSettingsTone.OK
                        LocationStatus.MISSING_PERMISSION -> ParentSettingsTone.ALERT
                        else -> ParentSettingsTone.WARN
                    },
                    actionLabel = LocationStatusPolicy.actionRes(locationStatus)?.let { getString(it) },
                    onAction = { onLocationStatusAction(locationStatus) },
                ),
            )
            add(webFilterLine())
            OnboardingPolicy.captureNoticeRes(BuildConfig.CAPTURE_NOTIFICATIONS, BuildConfig.CAPTURE_CALL_SMS)?.let {
                add(ParentSettingsLine(getString(it), ParentSettingsTone.NOTE))
            }
        }
        val copy = ParentSettingsCopy(
            title = getString(R.string.c01_parent_settings),
            pairedLine = getString(R.string.status_paired_title),
            lines = lines,
            finishProtection = if (missing.isEmpty()) {
                null
            } else {
                ParentSettingsRow(
                    resources.getQuantityString(R.plurals.setup_finish_protection, missing.size, missing.size),
                    openChecklist,
                )
            },
            rows = buildList {
                if (missing.isEmpty()) add(ParentSettingsRow(getString(R.string.setup_checklist_button), openChecklist))
                add(ParentSettingsRow(PrivacyPolicyLink.label(this@PairingActivity)) { PrivacyPolicyLink.open(this@PairingActivity) })
            },
            repair = ParentSettingsRow(getString(R.string.status_repair)) { askToRepair() },
            repairing = false,
            repairError = null,
            removeProtection = ParentSettingsRow(getString(R.string.status_remove_protection)) { askToRemoveProtection() },
            versionLine = "${getString(R.string.app_name)} ${BuildConfig.VERSION_NAME}",
        )
        replaceWithCompose {
            val repairState by RepairHandoffCoordinator.state.collectAsState()
            ParentSettingsScreen(
                copy.copy(
                    repairing = repairState == RepairHandoffState.IN_PROGRESS,
                    repairError = stringResource(R.string.repair_handoff_failed).takeIf { repairState == RepairHandoffState.FAILED },
                ),
            )
        }
    }

    /**
     * ADR-0039 D1: Parent Settings warning + handoff for a second OSRA Kids package on this phone.
     * Reachable only inside [showParentSettings] (behind parent PIN, while paired), and
     * [DuplicateAgentPolicy.parentSettingsTarget] refuses self or unpaired states. Launches the other
     * app ONLY when its signing certificate matches a known OSRA key; any foreign or unreadable
     * signature opens Android's App Info page with neutral wording (no mention of Remove protection or
     * parent PIN). Zero new manifest permissions and no device-admin list query.
     */
    private fun duplicateAgentLine(): ParentSettingsLine? {
        val target = com.familyshield.agent.capabilities.DuplicateAgentPolicy.parentSettingsTarget(
            ownPackage = packageName,
            result = duplicateAgentDetector.detect(),
            selfPaired = settings.isManagedWhenAlreadyActiveSync(),
        ) ?: return null
        val launchable = target.trust == com.familyshield.agent.capabilities.DuplicateAgentPolicy.SiblingTrust.OUR_APP &&
            runCatching { packageManager.getLaunchIntentForPackage(target.siblingPackage) }.getOrNull() != null
        val route = com.familyshield.agent.capabilities.DuplicateAgentPolicy.openRoute(target.trust, launchable)
        return when (route) {
            com.familyshield.agent.capabilities.DuplicateAgentPolicy.SiblingOpenRoute.LAUNCH_OTHER_APP ->
                ParentSettingsLine(
                    text = getString(R.string.duplicate_agent_parent_settings_warning),
                    tone = ParentSettingsTone.WARN,
                    actionLabel = getString(R.string.duplicate_agent_open_other_app),
                    onAction = { openDuplicateAgent() },
                )
            com.familyshield.agent.capabilities.DuplicateAgentPolicy.SiblingOpenRoute.APP_INFO_FALLBACK ->
                ParentSettingsLine(
                    text = getString(R.string.duplicate_agent_parent_settings_unverified),
                    tone = ParentSettingsTone.WARN,
                    actionLabel = getString(R.string.duplicate_agent_open_app_info),
                    onAction = { openDuplicateAgent() },
                )
        }
    }

    private fun openDuplicateAgent() {
        val target = com.familyshield.agent.capabilities.DuplicateAgentPolicy.parentSettingsTarget(
            ownPackage = packageName,
            result = duplicateAgentDetector.detect(),
            selfPaired = settings.isManagedWhenAlreadyActiveSync(),
        ) ?: return
        awaitingExternalSetupReturn = true
        val launchIntent =
            if (target.trust == com.familyshield.agent.capabilities.DuplicateAgentPolicy.SiblingTrust.OUR_APP) {
                runCatching { packageManager.getLaunchIntentForPackage(target.siblingPackage) }.getOrNull()
            } else {
                null
            }
        when (com.familyshield.agent.capabilities.DuplicateAgentPolicy.openRoute(target.trust, launchIntent != null)) {
            com.familyshield.agent.capabilities.DuplicateAgentPolicy.SiblingOpenRoute.LAUNCH_OTHER_APP -> {
                val siblingLaunchIntent = launchIntent ?: return
                com.familyshield.agent.capabilities.DuplicateAgentRemovalGrace.grant(
                    ownPackage = packageName,
                    siblingPackage = target.siblingPackage,
                    trust = target.trust,
                    pairingDeviceId = settings.deviceIdSync().orEmpty(),
                    nowElapsedMs = android.os.SystemClock.elapsedRealtime(),
                )
                siblingLaunchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                runCatching { startActivity(siblingLaunchIntent) }
            }
            com.familyshield.agent.capabilities.DuplicateAgentPolicy.SiblingOpenRoute.APP_INFO_FALLBACK -> {
                runCatching { openSettingsPage(RestrictedSettingsPolicy.appInfoIntent(target.siblingPackage)) }
            }
        }
    }

    /** "All 6 protection steps are on", or how many are. The numbers have one source: [OnboardingPolicy]. */
    private fun stepsLine(rows: List<OnboardingPolicy.Row>): String =
        OnboardingPolicy.progressLineRes(rows).let { line ->
            val done = OnboardingPolicy.formatWesternInt(line.done)
            val total = OnboardingPolicy.formatWesternInt(line.total)
            if (line.done == line.total) {
                getString(R.string.status_steps_all_on, total)
            } else {
                getString(R.string.status_steps_some_on, done, total)
            }
        }

    private fun protectionLines(): List<ParentSettingsLine> {
        val tier = deviceAdmin.tier()
        val safe = TamperPolicy.removalNeedsParentPin(tier, screenGuardOn = grants.isGranted(OnboardingPolicy.Grant.ACCESSIBILITY))
        val line = ParentSettingsLine(
            text = getString(if (safe) R.string.status_protection_admin else R.string.status_protection_alert_only),
            tone = if (safe) ParentSettingsTone.OK else ParentSettingsTone.ALERT,
            actionLabel = getString(R.string.status_turn_on).takeIf { tier == ProtectionTier.NONE },
            onAction = { launchAdminSheet() },
        )
        // Knox merely existing is not evidence of a stale row (#188): a parent-PIN removal
        // leaves this screen exactly like this and re-activation works. The stale-record
        // text is only shown after the sheet itself refused (deviceAdminLauncher above).
        val removed = AdminEnrolmentPolicy.statusNote(tier, deviceAdmin.wasAdminRemovedByParent) ==
            ProtectionStatusNote.REMOVED_BY_PARENT
        return if (removed) {
            listOf(line, ParentSettingsLine(getString(R.string.admin_parent_removal_note), ParentSettingsTone.NOTE))
        } else {
            listOf(line)
        }
    }

    private fun askToRepair() {
        if (RepairHandoffCoordinator.isInProgress()) return
        requirePin(TamperGuardActivity.REASON_REPAIR) {
            // #1647 Part 2 + follow-up (osra-security#139 point 3) + #1754: confirm plainly that protection and
            // remote control stop until reconnected, and run alert + clearPairing() in an application-scoped
            // single-flight coordinator. The page follows its StateFlow, so fold/rotation never drops completion or
            // failure feedback, and the row can't be tapped while the handoff runs.
            android.app.AlertDialog.Builder(this@PairingActivity)
                .setTitle(R.string.repair_confirm_title)
                .setMessage(R.string.repair_confirm_body)
                .setNegativeButton(R.string.repair_confirm_cancel, null)
                .setPositiveButton(R.string.repair_confirm_proceed) { _, _ ->
                    RepairHandoffCoordinator.startRepairHandoff(context = applicationContext, settings = settings)
                }
                .show()
        }
    }

    private fun askToRemoveProtection() {
        requirePinWithStatus(TamperGuardActivity.REASON_REMOVE) { pinVerified ->
            com.familyshield.agent.security.UninstallAlertNotifier
                .postProtectionRemovedImmediately(applicationContext)
            deviceAdmin.removeAdmin(pinVerified = pinVerified)
            lifecycleScope.launch {
                // Android takes the device admin away a moment later.
                for (check in 1..ADMIN_REMOVAL_CHECKS) {
                    kotlinx.coroutines.delay(ADMIN_REMOVAL_CHECK_MS)
                    if (!deviceAdmin.isAdminActive()) break
                }
                showProtectionOff()
            }
        }
    }

    /**
     * After "Remove protection" (lead, 31 Dec 2026; before, #1724 ended on Child Home without a word). The page never
     * says that protection is off while Android still has the device admin: then it is Child Home as before.
     */
    private fun showProtectionOff() {
        if (deviceAdmin.isAdminActive()) {
            finishGuidedSetupAndShowStatus()
            return
        }
        stopChildHomeRefresh()
        legacyStatusVisible = false
        statusScreenShown = true
        activeGuidedStage = GuidedStage.PROTECTION_OFF
        val copy = ProtectionOffCopy(
            title = getString(R.string.protection_off_title),
            body = getString(R.string.protection_off_body),
            uninstallLabel = getString(R.string.protection_off_uninstall),
            turnOnLabel = getString(R.string.protection_off_turn_on),
        )
        replaceWithCompose {
            ProtectionOffScreen(
                copy = copy,
                // Android's App info has the Uninstall button; opening the dialog directly needs one more permission.
                onUninstall = { runCatching { openSettingsPage(grants.appInfoIntent()) } },
                onTurnOn = { launchAdminSheet() },
            )
        }
    }

    // ---- pairing request ----

    /**
     * Claims the code, then waits for the parent's decision (plan 2.7): the claim answers 202 with a
     * claim id and a poll secret, and the device token arrives on the poll after the parent taps Allow.
     * [onWaiting] runs on the main thread once the claim is accepted. Throws [InvalidCodeException] for
     * an unknown code and [PairingRefusedException] with a message for every other ending.
     */
    private suspend fun claim(serverUrl: String, code: String, deviceName: String, onWaiting: () -> Unit): PairingResult =
        withContext(Dispatchers.IO) {
            // NOTE: testers type "192.168.1.5:3000" without a scheme; OkHttp would reject it.
            // Fail closed when blank — the form requires a server URL (no built-in default).
            val base = ServerUrls.normalize(serverUrl).ifBlank {
                throw PairingRefusedException(getString(R.string.pair_error_server))
            }
            // Captured once: the claim body and the fingerprint recorded after Allow must describe the
            // same report, or a resume would re-send one the server already stored.
            val capabilityReport = capabilityReporter.report()
                ?.let(com.familyshield.agent.capabilities.CapabilitiesPolicy::forPairingClaim)
            val deviceFingerprint = DeviceInstallationFingerprint.forContext(applicationContext)
            val body = JSONObject()
                .put("code", code)
                .put("platform", "android")
                .put("model", Build.MODEL ?: "unknown")
                .put("osVersion", Build.VERSION.RELEASE ?: "unknown")
                .put("deviceName", deviceName.ifBlank { Build.MODEL ?: "android-device" })
                .apply { deviceFingerprint?.let { put("deviceFingerprint", it) } }
                .apply { if (dataClearedDetected()) put("dataCleared", true) }
                // ADR-0034 A2: the same strict report a paired phone sends in telemetry. Absent when this
                // build cannot name itself, and the server then claims the phone without one rather than
                // refusing the claim.
                .apply { capabilityReport?.let { put("capabilities", JSONObject(it)) } }
                .toString()
                .toRequestBody(JSON_MEDIA_TYPE)
            val client = OkHttpClient.Builder()
                .connectTimeout(30, TimeUnit.SECONDS)
                .readTimeout(30, TimeUnit.SECONDS)
                .build()
            val request = Request.Builder().url("$base/v1/devices/pair/claim").post(body).build()
            val (claimId, pollSecret) = client.newCall(request).execute().use { response ->
                when (PairingApproval.claimStep(response.code)) {
                    PairingApproval.ClaimStep.WAITING_FOR_PARENT -> {
                        val json = JSONObject(response.body!!.string())
                        json.getString("claimId") to json.getString("pollSecret")
                    }
                    PairingApproval.ClaimStep.INVALID_CODE -> throw InvalidCodeException()
                    PairingApproval.ClaimStep.ALREADY_CLAIMED ->
                        throw PairingRefusedException(getString(R.string.pair_in_use))
                    PairingApproval.ClaimStep.CONSENT_REQUIRED ->
                        throw PairingRefusedException(getString(R.string.pair_consent))
                    PairingApproval.ClaimStep.FAILED ->
                        throw PairingFailure.ServerAnswer(response.code)
                }
            }
            withContext(Dispatchers.Main) { onWaiting() }

            val pollBody = JSONObject().put("pollSecret", pollSecret).toString()
            var approved: String? = null
            var lastPollStatus = 0
            val step = PairingApproval.awaitDecision(
                poll = {
                    val poll = Request.Builder()
                        .url("$base/v1/devices/pair/claims/$claimId/poll")
                        .post(pollBody.toRequestBody(JSON_MEDIA_TYPE))
                        .build()
                    client.newCall(poll).execute().use { response ->
                        lastPollStatus = response.code
                        if (response.code == 201) approved = response.body!!.string()
                        response.code
                    }
                },
                sleep = { delay(it) },
            )
            when (step) {
                PairingApproval.PollStep.APPROVED -> {
                    // #535 review (point 5): the report is stored with the device at Allow, so this is when it
                    // counts as accepted. Recorded only here: a claim the parent refuses must leave nothing
                    // behind, because nothing was stored.
                    capabilityReport?.let {
                        settings.recordReportedCapabilities(
                            com.familyshield.agent.capabilities.CapabilityUploadPolicy.fingerprint(it),
                        )
                    }
                    val json = JSONObject(approved!!)
                    val deviceId = when (val device = json.opt("device")) {
                        is JSONObject -> device.getString("id")
                        is String -> device
                        else -> throw PairingFailure.Unfinished("the answer has no device id")
                    }
                    PairingResult(
                        baseUrl = base,
                        token = json.getString("token"),
                        deviceId = deviceId,
                        childId = json.getString("childId"),
                        // BUG-001: without the paired secret every /internal alert is a 401.
                        hmacSecret = json.optString("hmacSecret").ifBlank { null },
                    )
                }
                PairingApproval.PollStep.DENIED ->
                    throw PairingRefusedException(getString(R.string.pair_denied))
                PairingApproval.PollStep.EXPIRED, PairingApproval.PollStep.TIMED_OUT ->
                    throw PairingRefusedException(getString(R.string.pair_expired))
                PairingApproval.PollStep.CONSENT_REQUIRED ->
                    throw PairingRefusedException(getString(R.string.pair_consent))
                PairingApproval.PollStep.PENDING, PairingApproval.PollStep.FAILED ->
                    throw PairingFailure.Unfinished("the wait ended with HTTP $lastPollStatus")
            }
        }

    private fun userMessage(e: Throwable): String = when (e) {
        is InvalidCodeException -> getString(R.string.pair_invalid_code)
        is PairingRefusedException -> e.message.orEmpty()
        is com.familyshield.agent.security.AlertPairing.CannotNote -> getString(R.string.pairing_secure_store_failed)
        else -> {
            android.util.Log.w("PairingActivity", PairingFailure.logLine(e))
            when (PairingFailure.of(e)) {
                PairingFailure.SERVER_ERROR -> getString(
                    R.string.setup_error_http,
                    OnboardingPolicy.formatWesternInt((e as PairingFailure.ServerAnswer).status),
                )
                PairingFailure.NO_CONNECTION -> getString(R.string.pair_network_error)
                PairingFailure.UNFINISHED -> getString(R.string.setup_error_unfinished)
            }
        }
    }

    private fun requestLocationPermission() {
        askedForPreciseLocation = hasOnlyApproximateLocation()
        couldExplainPreciseLocation = shouldShowRequestPermissionRationale(android.Manifest.permission.ACCESS_FINE_LOCATION)
        val perms = arrayOf(
            android.Manifest.permission.ACCESS_FINE_LOCATION,
            android.Manifest.permission.ACCESS_COARSE_LOCATION,
        )
        awaitingExternalSetupReturn = true
        TamperState.beginOwnPermissionPrompt()
        askedAndroidAtMs = android.os.SystemClock.elapsedRealtime()
        runCatching { locationPermissionLauncher.launch(perms) }
            .onFailure { TamperState.endOwnPermissionPrompt() }
    }

    /** False when the service was not started. */
    private fun startLocationServiceIfPermitted(): Boolean {
        // Issue #472: an unlinked phone has nothing to locate. Without this guard every launch after
        // an unlink started a location foreground service again — an ongoing notification on a device
        // the family was told it could uninstall.
        val consentPaused = runCatching {
            dagger.hilt.android.EntryPointAccessors.fromApplication(
                applicationContext,
                com.familyshield.agent.di.WorkerEntryPoint::class.java,
            ).consentState().isPaused()
        }.getOrDefault(false)
        if (!settings.mayCollectSync(consentCurrent = !consentPaused, scopeStillCurrent = !settings.unlinkPendingSync())) return false
        val hasFine = ContextCompat.checkSelfPermission(this, android.Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        val hasCoarse = ContextCompat.checkSelfPermission(this, android.Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
        if (hasFine || hasCoarse) {
            try {
                // NOTE: this is a *foreground* start — the activity is resumed when it runs — so the
                // while-in-use grant is enough and ACCESS_BACKGROUND_LOCATION is not a precondition
                // (issue #132). Background start sites (BootReceiver, AccessibilityMonitorService,
                // CommandDispatcher) go through LocationStartPolicy; see LocationServiceStartSitesTest.
                ContextCompat.startForegroundService(this, Intent(this, LocationService::class.java))
                return true
            } catch (e: Exception) {
                android.util.Log.e("PairingActivity", "Failed to start LocationService", e)
            }
        }
        return false
    }

    /**
     * Issue #221 D3: the status screen's fix action. "Allow all the time" is a separate OS prompt on
     * Android 10+ and must be launched on its own, exactly as [locationPermissionLauncher] does after
     * the while-in-use grant.
     */
    private fun onLocationStatusAction(status: LocationStatus) {
        when (status) {
            LocationStatus.MISSING_PERMISSION, LocationStatus.MISSING_BACKGROUND, LocationStatus.APPROXIMATE ->
                requestDisclosure(DisclosureTopic.LOCATION)
            LocationStatus.SERVICE_STOPPED -> {
                if (!startLocationServiceIfPermitted()) {
                    android.widget.Toast.makeText(
                        this,
                        getString(R.string.setup_retry_temporarily_unavailable),
                        android.widget.Toast.LENGTH_LONG,
                    ).show()
                }
                lifecycleScope.launch {
                    kotlinx.coroutines.delay(500)
                    refreshStatusScreen()
                }
            }
            LocationStatus.ACTIVE -> Unit
        }
    }

    /**
     * Starts LocationService (if permitted), schedules all periodic workers, and runs an immediate rules
     * sync and command poll.
     *
     * The poll is what moves the push token to the new device row (`CommandPoller` uploads it). The
     * periodic poll is `KEEP`, so on a re-pair it keeps its old schedule and does not run now; without
     * this fetch the token stayed on the old row, and the new row got no wake, until the next periodic
     * poll (Claude's #322 phone row, 2026-10-23).
     */
    private fun startAgent() {
        startLocationServiceIfPermitted()
        WorkScheduler.scheduleAll(this)
        ChildUpdateSchedule.schedule(this)
        CommandPollWorker.requestFetchNow(this)
        // Issue #1054: hydrate the FCM token right at pairing if onNewToken has not persisted one yet.
        lifecycleScope.launch(Dispatchers.IO) { com.familyshield.agent.push.PushTokenHydrator.hydrateIfMissing(settings) }
        runCatching {
            val consentPaused = dagger.hilt.android.EntryPointAccessors.fromApplication(
                applicationContext,
                com.familyshield.agent.di.WorkerEntryPoint::class.java,
            ).consentState().isPaused()
            com.familyshield.agent.recovery.ServiceRevivalScheduler.armStandingWatchdogIfNeeded(
                context = applicationContext,
                paired = settings.isManagedToStartNewSync(),
                consentPaused = consentPaused,
                unlinkPending = settings.unlinkPendingSync(),
            )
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

    private var callParentChoices by mutableStateOf<List<ParentCallContactDto>>(emptyList())
    private var showNoParentNumberDialog by mutableStateOf(false)
    private val childHomeSendState = androidx.compose.runtime.mutableStateOf(
        com.familyshield.agent.ui.home.TimeRequestSendState.IDLE,
    )
    private val childHomeCopyState = androidx.compose.runtime.mutableStateOf<com.familyshield.agent.ui.home.ChildHomeCopy?>(null)
    private var activityResumed: Boolean = false
    private var childHomeRefreshController: com.familyshield.agent.ui.home.ChildHomeRefreshController? = null
    private var childHomeRefreshJob: kotlinx.coroutines.Job? = null

    private fun isChildHomeEligible(): Boolean =
        !isFinishing && !isDestroyed && !forceLegacyStatusView

    private fun isChildHomeResumed(): Boolean =
        activityResumed && isChildHomeEligible()

    private fun startChildHomeRefresh() {
        stopChildHomeRefresh()
        if (!isChildHomeEligible()) return
        // Issue #1284 review (Codex): bind registration to repeatOnLifecycle(RESUMED) so:
        // (1) an inline render inside onResume() (before AndroidX dispatches ON_RESUME) starts as
        //     soon as ON_RESUME arrives rather than returning early and staying stale, and
        // (2) a suspended showStatus() completing after onPause() never registers while paused.
        childHomeRefreshJob = lifecycleScope.launch {
            lifecycle.repeatOnLifecycle(androidx.lifecycle.Lifecycle.State.RESUMED) {
                if (!isChildHomeEligible()) return@repeatOnLifecycle
                // #1442: ensure unlocked time spent directly on OSRA Child Home counts toward the
                // daily screen-on timer even if Accessibility did not emit a fresh window event.
                if (settings.isManagedWhenAlreadyActiveSync()) {
                    runCatching {
                        dagger.hilt.android.EntryPointAccessors.fromApplication(
                            applicationContext,
                            com.familyshield.agent.di.WorkerEntryPoint::class.java,
                        ).usageReporter().recordOwnHome(System.currentTimeMillis())
                    }
                }
                val controller = childHomeRefreshController ?: com.familyshield.agent.ui.home.ChildHomeRefreshController(
                    addRulesChangedListener = { listener -> rules.addRulesChangedListener(listener) },
                    removeRulesChangedListener = { listener -> rules.removeRulesChangedListener(listener) },
                    onRefresh = {
                        // #1442 (1499 fail 4): the 60 s tick also keeps the screen-time interval open while
                        // the child stays on Child Home, so it cannot stop at the 5-minute gap cap.
                        if (isChildHomeResumed()) {
                            runCatching {
                                dagger.hilt.android.EntryPointAccessors.fromApplication(
                                    applicationContext,
                                    com.familyshield.agent.di.WorkerEntryPoint::class.java,
                                ).usageReporter().recordOwnScreen(System.currentTimeMillis())
                            }
                        }
                        runOnUiThread {
                            if (isChildHomeResumed()) {
                                childHomeCopyState.value = buildChildHomeCopy()
                            }
                        }
                    },
                    isResumed = { isChildHomeResumed() },
                ).also { childHomeRefreshController = it }
                controller.start(this)
                try {
                    kotlinx.coroutines.awaitCancellation()
                } finally {
                    controller.stop()
                }
            }
        }
    }

    private fun stopChildHomeRefresh() {
        childHomeRefreshJob?.cancel()
        childHomeRefreshJob = null
        childHomeRefreshController?.stop()
    }

    private fun sendChildHomeTimeRequest(minutes: Int) {
        if (childHomeSendState.value == com.familyshield.agent.ui.home.TimeRequestSendState.SENDING) return
        childHomeSendState.value = com.familyshield.agent.ui.home.TimeRequestSendState.SENDING
        val nowMs = System.currentTimeMillis()
        val requestId = java.util.UUID.randomUUID().toString()
        val seenBeforeSend = com.familyshield.agent.enforcement.RequestReplyPolicy.timeDecisionKeys(
            rules.cachedRules()?.recentRequestDecisions.orEmpty(),
        )
        lifecycleScope.launch {
            val succeeded = com.familyshield.agent.ui.home.ChildHomePolicy.submitTimeRequest(
                minutes = minutes,
                nowMs = nowMs,
                postRequest = { allowed ->
                    kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                        runCatching {
                            api.postInternalAlert(
                                com.familyshield.agent.network.dto.AlertDto(
                                    childId = settings.childId(),
                                    deviceId = settings.deviceId(),
                                    severity = "info",
                                    category = "app_blocked",
                                    title = "Screen time requested",
                                    body = "Child asked for $allowed more minutes of screen time",
                                    metadata = mapOf(
                                        "requestType" to "time",
                                        "minutes" to allowed.toString(),
                                        "reason" to "daily_limit",
                                        "requestId" to requestId,
                                    ),
                                ),
                            )
                            Unit
                        }.onFailure { err ->
                            android.util.Log.w("PairingActivity", "C-01 time request failed", err)
                        }
                    }
                },
                persistPending = { pending ->
                    com.familyshield.agent.ui.home.ChildHomeStore.savePendingRequest(this@PairingActivity, pending)
                    com.familyshield.agent.enforcement.TimeRequestNoticeStore.recordRequestSent(
                        context = this@PairingActivity,
                        requestId = requestId,
                        sentAtMs = nowMs,
                        seenDecisionKeys = seenBeforeSend,
                    )
                },
            )
            if (succeeded) {
                childHomeSendState.value = com.familyshield.agent.ui.home.TimeRequestSendState.IDLE
                childHomeCopyState.value = buildChildHomeCopy()
            } else {
                childHomeSendState.value = com.familyshield.agent.ui.home.TimeRequestSendState.FAILED
            }
        }
    }

    private fun formatChildHomeDuration(totalMinutes: Int): String =
        com.familyshield.agent.enforcement.TimeRequestReplyNotice.formatDuration(this, totalMinutes)

    private fun batteryStepsOffered(): Boolean =
        !BatteryWayOut.busy(this, rules.isInternetPaused(), consent.isPaused()) && batteryWayOut.offered()

    /** ADR-0098: opens the battery steps when they are what is left. That page asks for the PIN itself. */
    private fun openBatteryWayOut(): Boolean {
        val turnAdminOn = batteryWayOut.leftOpen()
        val nothingElseLeft = OnboardingPolicy.canComplete(currentOnboardingRows()) &&
            !SetupCompletionStore.isFinalPagePendingForDevice(this, settings.deviceIdSync())
        if (!turnAdminOn && !(nothingElseLeft && batteryStepsOffered())) return false
        startActivity(BatteryWayOutActivity.intent(this, turnAdminOn))
        return true
    }

    private fun buildChildHomeCopy(): com.familyshield.agent.ui.home.ChildHomeCopy {
        val now = java.time.ZonedDateTime.now()
        val nowMs = System.currentTimeMillis()
        val ruleSet = rules.cachedRules()
        val usageSnapshot = rules.minutesSnapshot()
        val storedDecisions = com.familyshield.agent.ui.home.ChildHomeStore.decisions(this)
        // G5 (#1191 B1): sum only today's accepted bonus_time grants; never read ruleSet.bonusMinutesToday.
        val bonusMinutes = com.familyshield.agent.ui.home.ChildHomePolicy.bonusMinutesForToday(storedDecisions, now)
        val adultNames = ruleSet?.adultNames.orEmpty()
        val joinTwo: (String, String) -> String = { a, b -> getString(R.string.adults_join_two, a, b) }
        val joinThree: (String, String, String) -> String = { a, b, c -> getString(R.string.adults_join_three, a, b, c) }
        val adultsSpeaking = com.familyshield.agent.ui.home.AdultsNameFormatter.format(
            names = adultNames,
            fallback = getString(R.string.c01_adults_fallback_speaking),
            joinTwo = joinTwo,
            joinThree = joinThree,
        )
        val adultsAddressing = com.familyshield.agent.ui.home.AdultsNameFormatter.format(
            names = adultNames,
            fallback = getString(R.string.c01_adults_fallback_addressing),
            joinTwo = joinTwo,
            joinThree = joinThree,
        )

        val budget = com.familyshield.agent.ui.home.ChildHomePolicy.timeBudget(
            ruleSet = ruleSet,
            now = now,
            minutesUsedToday = usageSnapshot,
            localBonusMinutes = bonusMinutes,
            totalMinutesOverride = rules.totalMinutesUsedToday(),
        )
        if (ruleSet != null && Log.isLoggable(SCREEN_TIME_LOG_TAG, Log.DEBUG)) {
            val weekend = RuleEngine.isWeekend(ruleSet.screenTime, now.toLocalDateTime())
            val dayType = if (weekend) "weekend" else "school"
            Log.d(
                SCREEN_TIME_LOG_TAG,
                com.familyshield.agent.telemetry.ScreenTimeDiagnosticFormatter.format(
                    limitMinutes = budget.effectiveLimitMinutes ?: 0,
                    usedMinutes = budget.usedMinutes,
                    bonusMinutes = bonusMinutes,
                    dayType = dayType,
                    childLocalDate = now.toLocalDate(),
                ),
            )
        }
        val windDownMins = com.familyshield.agent.ui.home.ChildHomeStore.windDownMinutesLeft(this, nowMs)
        val nextRoutine = com.familyshield.agent.ui.home.ChildHomePolicy.nextRoutine(ruleSet, now)
        val bedtime = com.familyshield.agent.ui.home.ChildHomePolicy.bedtimeStart(ruleSet)
            ?.let { com.familyshield.agent.ui.home.AdultsNameFormatter.ltrIsolate(it) }

        val pending = com.familyshield.agent.ui.home.ChildHomeStore.pendingRequest(this)
        val pendingState = com.familyshield.agent.ui.home.ChildHomePolicy.pendingStatus(pending, nowMs)
        val pendingTitle = when {
            pending == null || pendingState == com.familyshield.agent.ui.home.PendingRequestStatus.NONE -> null
            pending.requestType == "time" && pending.minutes == 60 -> getString(R.string.c01_pending_time_title_1h)
            pending.requestType == "time" -> getString(
                R.string.c01_pending_time_title,
                com.familyshield.agent.ui.home.ChildHomePolicy.formatWesternInt(pending.minutes ?: 15),
            )
            else -> getString(
                R.string.c01_pending_access_title,
                com.familyshield.agent.ui.home.AdultsNameFormatter.firstStrongIsolate(pending.appLabel ?: getString(R.string.app_name)),
            )
        }
        val pendingSentLine = if (pending != null && pendingTitle != null) {
            val hhMm = com.familyshield.agent.ui.home.AdultsNameFormatter.ltrIsolate(
                com.familyshield.agent.ui.home.ChildHomePolicy.formatClockHhMm(pending.sentAtMs),
            )
            getString(R.string.c01_sent_to_line, adultsSpeaking, hhMm)
        } else {
            null
        }
        val pendingBadge = when (pendingState) {
            com.familyshield.agent.ui.home.PendingRequestStatus.WAITING -> getString(R.string.c01_waiting_reply)
            com.familyshield.agent.ui.home.PendingRequestStatus.NO_ANSWER_YET -> getString(R.string.c01_no_answer_yet)
            com.familyshield.agent.ui.home.PendingRequestStatus.NONE -> null
        }

        val decisionsUi = storedDecisions.map { item ->
            val timeStr = com.familyshield.agent.ui.home.AdultsNameFormatter.ltrIsolate(
                com.familyshield.agent.ui.home.ChildHomePolicy.formatClockHhMm(item.timestampMs),
            )
            val title = when (item.kind) {
                "bonus_time" -> {
                    val minsWestern = com.familyshield.agent.ui.home.ChildHomePolicy.formatWesternInt(item.minutes ?: 15)
                    if (!item.byName.isNullOrBlank()) {
                        getString(
                            R.string.c01_decision_bonus_named,
                            minsWestern,
                            com.familyshield.agent.ui.home.AdultsNameFormatter.firstStrongIsolate(item.byName),
                        )
                    } else {
                        getString(R.string.c01_decision_bonus_unnamed, minsWestern)
                    }
                }
                "pause_internet" -> getString(R.string.c01_decision_pause_internet)
                "resume_internet" -> getString(R.string.c01_decision_resume_internet)
                else -> getString(R.string.c01_decision_rules_updated)
            }
            val badge = if (item.todayOnly) {
                getString(R.string.c01_badge_today_only)
            } else {
                getString(R.string.c01_badge_working_on_phone)
            }
            com.familyshield.agent.ui.home.ChildDecisionItemUi(
                title = title,
                subtitle = timeStr,
                badge = badge,
            )
        }

        val activityItems = com.familyshield.agent.ui.home.ChildActivityPolicy.lines(usageSnapshot) { pkg ->
            runCatching {
                packageManager.getApplicationLabel(packageManager.getApplicationInfo(pkg, 0)).toString()
            }.getOrNull()
        }.map { line ->
            val name = when (line) {
                is com.familyshield.agent.ui.home.ChildActivityLine.OwnApp -> getString(R.string.c01_activity_own_app)
                is com.familyshield.agent.ui.home.ChildActivityLine.App -> line.label
                is com.familyshield.agent.ui.home.ChildActivityLine.OtherApps -> getString(R.string.c01_activity_other_apps)
            }
            com.familyshield.agent.ui.home.ChildActivityItemUi(
                appName = com.familyshield.agent.ui.home.AdultsNameFormatter.firstStrongIsolate(name),
                durationText = formatChildHomeDuration(line.minutes),
            )
        }

        val hasLimit = budget.effectiveLimitMinutes != null && budget.remainingMinutes != null
        val ringNumber = com.familyshield.agent.ui.home.ChildHomePolicy.formatWesternInt(budget.remainingMinutes ?: 0)
        val timeLeftHeadline = if (hasLimit) {
            getString(R.string.c01_time_left_today, formatChildHomeDuration(budget.remainingMinutes!!))
        } else {
            getString(R.string.c01_no_daily_limit)
        }
        val usedOfLimitLine = if (hasLimit) {
            getString(
                R.string.c01_used_of_limit,
                formatChildHomeDuration(budget.usedMinutes),
                formatChildHomeDuration(budget.effectiveLimitMinutes!!),
            )
        } else {
            getString(R.string.c01_used_today_only, formatChildHomeDuration(budget.usedMinutes))
        }

        val nextRoutineLine = if (nextRoutine != null) {
            getString(
                R.string.c01_next_routine_line,
                com.familyshield.agent.ui.home.AdultsNameFormatter.firstStrongIsolate(nextRoutine.name),
                com.familyshield.agent.ui.home.AdultsNameFormatter.ltrIsolate(nextRoutine.startHhMm),
                formatChildHomeDuration(nextRoutine.startsInMinutes),
            )
        } else {
            getString(R.string.c01_next_routine_none)
        }

        val headerTitle = getString(R.string.c01_header_title)
        val avatarInitial = headerTitle.trim().firstOrNull()?.uppercaseChar()?.toString() ?: "O"
        val showFinishSetup = SetupResumePolicy.shouldShowFinishSetupRow(
            finalPagePending = SetupCompletionStore.isFinalPagePendingForDevice(this, settings.deviceIdSync()),
            requiredGrantsComplete = OnboardingPolicy.canComplete(currentOnboardingRows()),
        )
        // ADR-0098: Device admin was left off in the middle of the battery steps, or those steps are what is missing.
        val adminLeftOff = batteryWayOut.leftOpen()
        val finishRow = showFinishSetup || batteryStepsOffered()
        val updateCard = ChildUpdateSchedule.readyUpdateCard(this)

        return com.familyshield.agent.ui.home.ChildHomeCopy(
            avatarInitial = avatarInitial,
            headerTitle = headerTitle,
            callParentLabel = getString(R.string.c01_call_parent),
            windDownBanner = windDownMins?.let { getString(R.string.c01_wind_down_banner, formatChildHomeDuration(it)) },
            hasDailyLimit = hasLimit,
            ringNumber = com.familyshield.agent.ui.home.AdultsNameFormatter.ltrIsolate(ringNumber),
            ringUnit = getString(R.string.c01_ring_unit_min),
            ringFraction = budget.remainingFraction,
            timeLeftHeadline = timeLeftHeadline,
            usedOfLimitLine = usedOfLimitLine,
            askMoreTimeLabel = getString(R.string.c01_ask_more_time),
            nextLabel = getString(R.string.c01_next_label),
            nextRoutineLine = nextRoutineLine,
            nextRoutineName = nextRoutine?.let {
                com.familyshield.agent.ui.home.AdultsNameFormatter.firstStrongIsolate(it.name)
            },
            nextRoutineTime = nextRoutine?.let {
                com.familyshield.agent.ui.home.AdultsNameFormatter.ltrIsolate(it.startHhMm)
            },
            bedtimeLabel = getString(R.string.c01_bedtime_label),
            bedtimeValue = bedtime,
            pendingTitle = pendingTitle,
            pendingSentLine = pendingSentLine,
            pendingBadge = pendingBadge,
            pendingIsWaiting = pendingState == com.familyshield.agent.ui.home.PendingRequestStatus.WAITING,
            pendingTimeSentAtMs = pending?.takeIf { it.requestType == "time" }?.sentAtMs,
            latestTimeAnswer = childHomeTimeAnswer(storedDecisions),
            latestSectionLabel = getString(R.string.c01_latest_from_adults, adultsSpeaking),
            seeAllLabel = getString(R.string.c01_see_all),
            latestDecision = decisionsUi.firstOrNull(),
            whatAdultsSeeTitle = getString(R.string.c01_what_adults_see, adultsSpeaking),
            whatAdultsSeeSubtitle = getString(R.string.c01_rules_and_shared),
            myActivityTitle = getString(R.string.c01_my_activity),
            myActivitySubtitle = getString(R.string.c01_same_numbers, adultsSpeaking),
            openLabel = getString(R.string.c01_open),
            sendSosLabel = getString(R.string.c01_send_sos, adultsSpeaking),
            sendSosName = adultsSpeaking,
            tabTodayLabel = getString(R.string.c01_tab_today),
            tabRequestsLabel = getString(R.string.c01_tab_requests),
            tabMessagesLabel = getString(R.string.c01_tab_messages),
            requestsHeaderTitle = getString(R.string.c01_requests_title),
            requestsGoesToLine = getString(R.string.c01_goes_to, adultsAddressing),
            requestQuestionLabel = getString(R.string.c03_question_label),
            requestOptions = childHomeRequestOptions(),
            requestPreviewEyebrow = getString(R.string.c03_preview_eyebrow, adultsAddressing),
            requestSendLabel = getString(R.string.c03_send_request),
            requestSendingLabel = getString(R.string.c03_sending),
            requestWaitingLabel = getString(R.string.c01_waiting_reply),
            requestAnswerLabel = getString(R.string.c01_step_answer),
            requestsDisabledLine = getString(R.string.c01_requests_no_limit),
            requestFailedLine = getString(R.string.c01_request_failed),
            messagesHeaderTitle = getString(R.string.c01_messages_title),
            messagesEmptyLine = getString(R.string.c01_messages_empty, adultsSpeaking),
            allDecisions = decisionsUi,
            transparencyLines = listOf(
                getString(R.string.c01_transparency_apps),
                getString(R.string.c01_transparency_location),
                getString(R.string.c01_transparency_safety, adultsAddressing),
            ),
            openDeviceSetupLabel = getString(R.string.c01_open_device_setup),
            parentSettingsTitle = getString(R.string.c01_parent_settings),
            parentSettingsSubtitle = getString(R.string.c01_parent_settings_subtitle),
            finishSetupTitle = when {
                adminLeftOff -> getString(R.string.battery_way_out_admin_on)
                finishRow -> getString(R.string.c01_finish_setup_title)
                else -> ""
            },
            finishSetupSubtitle = when {
                adminLeftOff -> getString(R.string.battery_way_out_admin_still_off)
                finishRow -> getString(R.string.c01_finish_setup_subtitle)
                else -> ""
            },
            updateReadyTitle = updateCard?.title.orEmpty(),
            updateReadyBody = updateCard?.body.orEmpty(),
            updateReadyButtonLabel = updateCard?.buttonLabel.orEmpty(),
            activityItems = activityItems,
            activityEmptyLine = getString(R.string.c01_activity_empty),
            dialogCloseLabel = getString(R.string.c01_close),
        )
    }

    /** The same three amounts and sentences as the Ask a parent screen (#1577). */
    private fun childHomeRequestOptions(): List<com.familyshield.agent.ui.request.AskDurationOptionUi> {
        fun minutes(minutes: Int, amountRes: Int) = com.familyshield.agent.ui.request.AskDurationOptionUi(
            minutes = minutes,
            amountLabel = getString(amountRes),
            previewSentence = getString(
                R.string.c03_preview_sentence,
                com.familyshield.agent.ui.home.AdultsNameFormatter.ltrIsolate(
                    com.familyshield.agent.ui.home.ChildHomePolicy.formatWesternInt(minutes),
                ),
            ),
        )
        return listOf(
            minutes(15, R.string.c03_option_15_amount),
            minutes(30, R.string.c03_option_30_amount),
            com.familyshield.agent.ui.request.AskDurationOptionUi(
                minutes = 60,
                amountLabel = getString(R.string.c03_option_60_amount),
                previewSentence = getString(R.string.c03_preview_sentence_1h),
            ),
        )
    }

    /** The newest extra time a parent gave, worded as the answer to a request. */
    private fun childHomeTimeAnswer(
        decisions: List<com.familyshield.agent.ui.home.ChildDecisionRecord>,
    ): com.familyshield.agent.ui.home.ChildTimeAnswerUi? {
        val bonus = decisions.firstOrNull { it.kind == "bonus_time" && (it.minutes ?: 0) > 0 } ?: return null
        val minutes = com.familyshield.agent.ui.home.AdultsNameFormatter.ltrIsolate(
            com.familyshield.agent.ui.home.ChildHomePolicy.formatWesternInt(bonus.minutes ?: 0),
        )
        return com.familyshield.agent.ui.home.ChildTimeAnswerUi(
            receivedAtMs = bonus.timestampMs,
            title = getString(R.string.c03_reply_granted_title, minutes),
            line = getString(R.string.c03_reply_granted_line),
            amountLabel = childHomeRequestOptions().firstOrNull { it.minutes == bonus.minutes }?.amountLabel,
        )
    }

    /** Parent settings follows the state itself; only the end of the handoff changes the page. */
    private fun applyRepairHandoffState(state: RepairHandoffState) {
        if (isFinishing || isDestroyed || state != RepairHandoffState.COMPLETED) return
        if (RepairHandoffCoordinator.acknowledgeCompleted()) {
            activeGuidedStage = null
            skippedPermissionSteps.clear()
            showForm()
        }
    }

    // ---- view helpers ----

    private fun replaceWith(build: LinearLayout.() -> Unit) {
        accessibilityBindObserver.stop()
        retryScreenShown = false
        pinPageShown = false
        val pad = (16 * resources.displayMetrics.density).toInt()
        padRoot(pad)
        root.removeAllViews()
        // These pages use the plain light window theme, also when the phone is in dark mode.
        val background = obtainStyledAttributes(intArrayOf(android.R.attr.colorBackground))
        paintBars(background.getColor(0, Color.WHITE), light = true)
        background.recycle()
        root.build()
    }

    /** Also used when a page is replaced: Android reports the bars only when they change, not for each page. */
    private fun padRoot(pad: Int) {
        pagePadding = pad
        val p = SystemBarPadding.of(pad, systemBars.left, systemBars.top, systemBars.right, systemBars.bottom)
        root.setPadding(p.left, p.top, p.right, p.bottom)
    }

    /**
     * The bars take the colour of the page, with icons that can be read on it. Up to Android 14 they had colours of
     * their own, grey and black (UI/UX Bureau, #1992). From Android 15 they are see-through and show [root], which
     * is padded by their height. [bottom] differs from [color] only on child home, where it continues the tab bar.
     */
    @Suppress("DEPRECATION")
    private fun paintBars(color: Int, light: Boolean, bottom: Int = color) {
        root.background = object : ColorDrawable(color) {
            private val strip = Paint().apply { this.color = bottom }

            override fun draw(canvas: Canvas) {
                super.draw(canvas)
                val b = bounds
                canvas.drawRect(b.left.toFloat(), (b.bottom - root.paddingBottom).toFloat(), b.right.toFloat(), b.bottom.toFloat(), strip)
            }
        }
        window.statusBarColor = color
        window.navigationBarColor = bottom
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.isAppearanceLightStatusBars = light
        controller.isAppearanceLightNavigationBars = light
    }

    private fun replaceWithCompose(tabBar: Boolean = false, content: @androidx.compose.runtime.Composable () -> Unit) {
        accessibilityBindObserver.stop()
        retryScreenShown = false
        pinPageShown = false
        padRoot(0)
        root.removeAllViews()
        val dark = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
        val palette = OsraTheme.paletteFor(dark)
        paintBars(palette.page.toArgb(), light = !dark, bottom = (if (tabBar) palette.card else palette.page).toArgb())
        root.addView(
            ComposeView(this).apply {
                setViewCompositionStrategy(ViewCompositionStrategy.DisposeOnViewTreeLifecycleDestroyed)
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.MATCH_PARENT,
                )
                setContent {
                    OsraTheme.OsraTheme {
                        content()
                    }
                }
            },
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.MATCH_PARENT,
                1f,
            ),
        )
    }

    private fun label(text: String): TextView = TextView(this).apply { this.text = text }

    private fun renderC05Agreement(rows: List<OnboardingPolicy.Row>, ruleSet: RuleSetDto?) {
        val brand = getString(R.string.brand_header)
        val noticeRes = OnboardingPolicy.captureNoticeRes(
            BuildConfig.CAPTURE_NOTIFICATIONS,
            BuildConfig.CAPTURE_CALL_SMS,
        )
        // #1287 finding 5: the optional grant is offered only while it is missing, and once both
        // permissions are held the section says so with the Bureau's done line instead of disappearing.
        val callSmsGranted = COMMS_PERMISSIONS.all {
            checkSelfPermission(it) == android.content.pm.PackageManager.PERMISSION_GRANTED
        }
        val offerCallSms = BuildConfig.CAPTURE_CALL_SMS && !callSmsGranted
        val callSmsDone = BuildConfig.CAPTURE_CALL_SMS && callSmsGranted
        val copy = FamilyAgreementCopy(
            brandLabel = brand,
            stage = SetupStage.FINISH,
            title = getString(R.string.c05_agreement_title),
            body = getString(R.string.c05_agreement_body),
            progressLine = progressLine(rows),
            rulesCard = buildFamilyRulesCard(ruleSet),
            captureNotice = noticeRes?.let { getString(it) },
            optionalCallSmsPrompt = if (offerCallSms) getString(FullSetupTexts.callSmsInvite) else null,
            optionalCallSmsButton = if (offerCallSms) getString(FullSetupTexts.callSmsButton) else null,
            optionalCallSmsDone = if (callSmsDone) getString(FullSetupTexts.callSmsDone) else null,
            finishButton = getString(R.string.c05_agreement_finish),
        )
        replaceWithCompose {
            OnboardingFamilyAgreementScreen(
                copy = copy,
                onGrantCallSms = if (offerCallSms) {
                    { launchCommsPermissions() }
                } else {
                    null
                },
                onFinish = { finishGuidedSetupAndShowStatus() },
            )
        }
    }

    /**
     * C-05 (#1208 B2): builds the real family rules summary from the cached [RuleSetDto] (daily
     * limit, bedtime, school hours, blocked categories). Returns null when there are no cached
     * rules so the agreement screen hides the section instead of repeating "What OSRA checks".
     */
    private fun buildFamilyRulesCard(ruleSet: RuleSetDto?): FamilyRulesCardCopy? {
        val summary = OnboardingPolicy.agreementRulesSummary(ruleSet) ?: return null
        val items = buildList {
            summary.dailyLimitMinutes?.let { mins ->
                add(
                    FamilyRuleItemCopy(
                        label = getString(R.string.c05_rule_daily_limit_title),
                        value = formatRuleDuration(mins),
                    ),
                )
            }
            if (summary.bedtimeStart != null && summary.bedtimeEnd != null) {
                add(
                    FamilyRuleItemCopy(
                        label = getString(R.string.block_window_bedtime),
                        value = getString(R.string.c05_rule_time_window, summary.bedtimeStart, summary.bedtimeEnd),
                    ),
                )
            }
            if (summary.schoolStart != null && summary.schoolEnd != null) {
                add(
                    FamilyRuleItemCopy(
                        label = getString(R.string.block_window_school),
                        value = getString(R.string.c05_rule_time_window, summary.schoolStart, summary.schoolEnd),
                    ),
                )
            }
            if (summary.blockedCategories.isNotEmpty()) {
                val sep = getString(R.string.list_separator)
                val labels = summary.blockedCategories.joinToString(sep) { slug ->
                    OnboardingPolicy.webCategoryLabelRes(slug)?.let { getString(it) } ?: slug
                }
                add(
                    FamilyRuleItemCopy(
                        label = getString(R.string.c05_rule_blocked_categories_title),
                        value = labels,
                    ),
                )
            }
        }
        return items.takeIf { it.isNotEmpty() }?.let { FamilyRulesCardCopy(it) }
    }

    private fun formatRuleDuration(totalMinutes: Int): String {
        val hours = totalMinutes / 60
        val minutes = totalMinutes % 60
        val hoursStr = if (hours > 0) {
            resources.getQuantityString(
                R.plurals.c05_rule_hours,
                hours,
                OnboardingPolicy.formatWesternInt(hours),
            )
        } else {
            null
        }
        val minsStr = if (minutes > 0 || hours == 0) {
            resources.getQuantityString(
                R.plurals.c05_rule_minutes,
                minutes,
                OnboardingPolicy.formatWesternInt(minutes),
            )
        } else {
            null
        }
        return when {
            hoursStr != null && minsStr != null -> getString(R.string.c05_rule_hours_and_minutes, hoursStr, minsStr)
            hoursStr != null -> hoursStr
            else -> minsStr.orEmpty()
        }
    }

    /** The header line, resolved in the phone's language with Western digits (#1208 Arabic Bureau). */
    private fun progressLine(rows: List<OnboardingPolicy.Row>): String =
        OnboardingPolicy.progressLineRes(rows).let { line ->
            if (line.textRes == R.string.onboarding_progress_complete) {
                getString(line.textRes)
            } else {
                getString(
                    line.textRes,
                    OnboardingPolicy.formatWesternInt(line.done),
                    OnboardingPolicy.formatWesternInt(line.total),
                )
            }
        }

    private fun editText(initial: String, inputType: Int): EditText =
        EditText(this).apply {
            setText(initial)
            this.inputType = inputType
        }

    private fun labeled(caption: String, field: EditText): LinearLayout =
        LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(label(caption))
            addView(field)
        }

    private class InvalidCodeException : Exception()

    /** A pairing that ended for a reason the person can act on; [message] says what to do. */
    private class PairingRefusedException(message: String) : Exception(message)

    private data class PairingResult(
        val baseUrl: String,
        val token: String,
        val deviceId: String,
        val childId: String,
        val hmacSecret: String?,
    )

    companion object {
        private const val SCREEN_TIME_LOG_TAG = "OsraScreenTime"
        private const val RETRY_FEEDBACK_MS: Long = 700L
        private const val ADMIN_REMOVAL_CHECKS = 10
        private const val ADMIN_REMOVAL_CHECK_MS: Long = 300L
        /** Launched after a parent-PIN-verified `manageSpaceActivity` gate to open OSRA's reset/setup controls. */
        const val EXTRA_OPEN_DEVICE_SETUP = "open_device_setup"
        /** Process-local single-use approval token paired with [EXTRA_OPEN_DEVICE_SETUP] (osra-security#138). */
        const val EXTRA_OPEN_DEVICE_SETUP_TOKEN = "open_device_setup_token"

        private val JSON_MEDIA_TYPE = "application/json; charset=utf-8".toMediaType()

        /** Roadmap 3.2: the reviewed payload survives an activity recreation. */
        private const val KEY_SCANNED_QR = "scanned_pair_qr"

        /** #433 review (c): what the person typed survives a fold or a rotation. */
        private const val KEY_TYPED_SERVER = "typed_pair_server"
        private const val KEY_TYPED_CODE = "typed_pair_code"
        private const val KEY_DISCLOSURE_ASKED = "disclosure_asked"
        private const val KEY_DISCLOSURE_WITHOUT_PAIRING = "disclosure_without_pairing"
        private const val KEY_TYPED_NAME = "typed_pair_name"
        private const val KEY_WELCOME_COMPLETED = "welcome_completed"
        private const val KEY_GUIDED_STAGE = "guided_stage"
        private const val KEY_GUIDED_FIRST_RUN = "guided_first_run"
        private const val KEY_FORCE_CHECKLIST_VIEW = "force_checklist_view"
        private const val KEY_LEGACY_STATUS_VISIBLE = "legacy_status_visible"
        private const val KEY_AWAITING_EXTERNAL_RETURN = "awaiting_external_return"
        private const val KEY_PAIRED_IN_THIS_VISIT = "paired_in_this_visit"
        private const val KEY_PENDING_GUIDE_GRANT = "pending_guide_grant"
        private const val KEY_ACCESSIBILITY_SETTINGS_OPENED = "accessibility_settings_opened"
        private const val KEY_SKIPPED_GRANTS = "skipped_permission_grants"

        /** Feature #6 runtime permissions (declared in the manifest; prompted, not required). */
        private val COMMS_PERMISSIONS = arrayOf(
            android.Manifest.permission.READ_CALL_LOG,
            android.Manifest.permission.READ_SMS,
        )
    }
}
