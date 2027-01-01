package com.familyshield.agent.services

import android.Manifest
import android.accessibilityservice.AccessibilityService
import android.content.BroadcastReceiver
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.SystemClock
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.receivers.InstallAlertDelivery
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WindowReason
import com.familyshield.agent.enforcement.AppBlocker
import com.familyshield.agent.enforcement.BedtimeLockOverrideStore
import com.familyshield.agent.enforcement.BedtimeLockPolicy
import com.familyshield.agent.enforcement.BlockRaiseCheck
import com.familyshield.agent.enforcement.BlockRaiseCheckPolicy
import com.familyshield.agent.enforcement.BlockRaisePolicy
import com.familyshield.agent.enforcement.LateEventRead
import com.familyshield.agent.enforcement.BlockScreenExit
import com.familyshield.agent.enforcement.BypassAlertFloor
import com.familyshield.agent.enforcement.EssentialPackages
import com.familyshield.agent.enforcement.FilterRecoveryPolicy
import com.familyshield.agent.enforcement.IncomingRingWindow
import com.familyshield.agent.enforcement.LockEnforcementPolicy
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.enforcement.OverlayRetryBudget
import com.familyshield.agent.enforcement.OwnPages
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.enforcement.RetryDecision
import com.familyshield.agent.enforcement.VisibleBlockStep
import com.familyshield.agent.enforcement.VisibleWindow
import com.familyshield.agent.enforcement.WindowBounds
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.commands.RingActivity
import com.familyshield.agent.commands.RingReentryPolicy
import com.familyshield.agent.commands.Ringer
import com.familyshield.agent.enforcement.WindowLayout
import com.familyshield.agent.enforcement.WindowSnapshot
import com.familyshield.agent.security.GuardAttemptWindow
import com.familyshield.agent.security.GuardDebouncePolicy
import com.familyshield.agent.security.GuardDismissSettlePolicy
import com.familyshield.agent.security.GuardWindow
import com.familyshield.agent.security.GuardCoverPolicy
import com.familyshield.agent.security.GuardGateState
import com.familyshield.agent.security.GuardPageLook
import com.familyshield.agent.security.LauncherUninstallPolicy
import com.familyshield.agent.security.LauncherUninstallTracker
import com.familyshield.agent.security.ParentPinStore
import com.familyshield.agent.security.SettingsTaskTeardownPolicy
import com.familyshield.agent.security.TamperAlertWorker
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.security.TamperGuardTaskActivity
import com.familyshield.agent.security.TamperScreen
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.security.E06ShadeDiagnostics
import com.familyshield.agent.security.ShadePolicy
import com.familyshield.agent.security.SystemDialogPolicy
import com.familyshield.agent.security.TamperScreenPolicy
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.social.SocialCapture
import com.familyshield.agent.sos.SosActivity
import com.familyshield.agent.telemetry.FOREGROUND_HEARTBEAT_MS
import com.familyshield.agent.telemetry.UsageReporter
import com.familyshield.agent.ui.request.AskParentActivity
import com.familyshield.agent.vpn.FilterVpnService
import com.familyshield.agent.vpn.SuggestiveSiteVisitReporter
import com.familyshield.agent.vpn.VpnState
import com.familyshield.agent.update.ChildUpdateSchedule
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject

@AndroidEntryPoint
class AccessibilityMonitorService : AccessibilityService() {
    @Inject lateinit var rules: RuleRepository
    @Inject lateinit var blocker: AppBlocker
    @Inject lateinit var usage: UsageReporter
    @Inject lateinit var social: SocialCapture
    @Inject lateinit var searches: com.familyshield.agent.social.SearchCapture
    @Inject lateinit var urlGuard: com.familyshield.agent.vpn.UrlCategoryGuard
    @Inject lateinit var settings: AgentSettings
    @Inject lateinit var consentState: ConsentState
    @Inject lateinit var pinStore: ParentPinStore
    @Inject lateinit var deviceAdmin: com.familyshield.agent.security.DeviceAdminManager

    /** Issue #83 review F1 / #165: what the OS says a package is, shared with [AppBlocker]'s overlay guard. */
    @Inject lateinit var packageFacts: PackageFacts

    /** #1066 A: the install alert raised from this service's runtime PACKAGE_ADDED registration. */
    @Inject lateinit var api: ApiService

    /** Issue #1174 & osra-security#80: live grant state + one-way completion latch so enforcement
     *  waits ONLY until required grants finish the first time for this device id, never weakening
     *  blocking if a grant is later revoked, and avoiding per-event IPC once latched. */
    private val grantChecks by lazy {
        com.familyshield.agent.setup.GrantChecks(this, deviceAdmin)
    }

    @Volatile private var latchedCompletedDeviceId: String? = null
    private var lastIncompleteGrantCheckElapsedMs: Long = 0L
    private var lastIncompleteMissingGrants: List<com.familyshield.agent.setup.OnboardingPolicy.Grant> = emptyList()

    private fun requiredGrantsIncompleteForPairedDevice(): Boolean {
        if (!settings.isManagedWhenAlreadyActiveSync()) return false
        val deviceId = settings.deviceIdSync()
        if (deviceId != null && latchedCompletedDeviceId == deviceId) return false
        val upgradeSeeded = com.familyshield.agent.setup.SetupCompletionStore.seedUpgradeLatchIfNeeded(this, deviceId)
        val alreadyCompleted = com.familyshield.agent.setup.SetupCompletionStore.isCompletedForDevice(this, deviceId)
        if (alreadyCompleted && !upgradeSeeded) {
            latchedCompletedDeviceId = deviceId
            return false
        }
        val nowElapsed = SystemClock.elapsedRealtime()
        val missing: List<com.familyshield.agent.setup.OnboardingPolicy.Grant> = if (lastIncompleteGrantCheckElapsedMs != 0L &&
            nowElapsed - lastIncompleteGrantCheckElapsedMs < com.familyshield.agent.setup.FirstRunOrderPolicy.INCOMPLETE_RECHECK_INTERVAL_MS
        ) {
            lastIncompleteMissingGrants
        } else {
            val rows = com.familyshield.agent.setup.OnboardingPolicy.rows(
                com.familyshield.agent.BuildConfig.CAPTURE_NOTIFICATIONS,
                Build.MANUFACTURER,
            ) { grantChecks.isGranted(it) }
            // #442: the same rule as the setup list. Android's own grant decides here, not whether someone agreed.
            val usageOptional = com.familyshield.agent.setup.AppInfoSharing.setupMayFinishWithout(
                com.familyshield.agent.setup.AppInfoSharing.choice(this),
            )
            val computed = com.familyshield.agent.setup.OnboardingPolicy.missingRequired(rows)
                .filterNot { usageOptional && it == com.familyshield.agent.setup.OnboardingPolicy.Grant.USAGE_ACCESS }
            lastIncompleteGrantCheckElapsedMs = nowElapsed
            lastIncompleteMissingGrants = computed
            computed
        }
        val ready = missing.isEmpty()
        if (ready && deviceId != null) {
            com.familyshield.agent.setup.SetupCompletionStore.markCompleted(this, deviceId)
            latchedCompletedDeviceId = deviceId
        }
        val suppressed = com.familyshield.agent.setup.FirstRunOrderPolicy.shouldSuppressEnforcement(
            paired = true,
            requiredGrantsReady = ready,
            setupCompletedOnce = alreadyCompleted || (ready && deviceId != null),
        )
        if (!ready && deviceId != null) {
            val fingerprint = com.familyshield.agent.setup.FirstRunOrderPolicy.missingGrantsFingerprint(missing)
            val lastNotified = com.familyshield.agent.setup.SetupCompletionStore.lastNotifiedMissingFingerprint(this, deviceId)
            if (com.familyshield.agent.setup.FirstRunOrderPolicy.shouldEnqueueMissingAlert(
                    paired = true,
                    setupCompletedOnce = alreadyCompleted,
                    currentFingerprint = fingerprint,
                    lastNotifiedFingerprint = lastNotified,
                    upgradeSeeded = upgradeSeeded,
                )
            ) {
                com.familyshield.agent.setup.SetupCompletionStore.recordNotifiedMissingFingerprint(this, deviceId, fingerprint)
                val labels = missing.map { getString(it.titleRes) }
                runCatching {
                    TamperAlertWorker.enqueueAndPostImmediately(
                        this,
                        TamperAlertWorker.TYPE_SETUP_INCOMPLETE,
                        detail = com.familyshield.agent.setup.FirstRunOrderPolicy.missingPermissionsAlertBody(labels),
                        app = fingerprint,
                    )
                }.onFailure { Log.w(TAG, "could not enqueue setup-incomplete alert (#1174)", it) }
            }
            if (alreadyCompleted && upgradeSeeded) {
                // Upgraded phone reported its newly required missing grants once; cache latch in memory
                // so future events avoid per-event IPC while keeping full protection active.
                latchedCompletedDeviceId = deviceId
            }
        }
        return suppressed
    }

    private var lastLocationCheckMs = 0L
    private var lastGuardMs = 0L
    private var lastCountedGuardMs = 0L
    private var lastCountedGuardScreen: String? = null
    private var lastCountedGuardPackage: String? = null

    /** #1530: a long-press on our home-screen icon, then a tap on "Uninstall" (MIUI / HyperOS silent uninstall). */
    private val launcherUninstall = LauncherUninstallTracker()

    /**
     * osra-security#29: the unbind handler writes two settings rows and both setters suspend. A service has no
     * lifecycle scope, and those writes must outlive the immediate unbind, so it gets its own.
     */
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val siteVisits by lazy {
        SuggestiveSiteVisitReporter(api, settings, rules, consentState, serviceScope)
    }

    /**
     * Antigravity's R2 on #813: whether we held a location grant when the current PermissionController window was
     * entered. Latched on entry and cleared on leaving, so a parent granting "Allow all the time" during setup does
     * not trip the gate 50 ms later on the content change that follows the tap.
     */
    private var permissionWindowLocationActive: Boolean? = null

    /**
     * Antigravity's first note on Part 2: the special-access pages carry an inline toggle, so the moment a parent
     * flips it on during onboarding the grants change and a content change fires on the same window — which would
     * slam the gate over the parent's own setup. The set is latched on **entering** Settings and cleared on leaving,
     * so the visit is judged by what we held when it began.
     */
    private var specialAccessLatch: Set<TamperScreenPolicy.SpecialAccess>? = null

    /**
     * The location grant right now, in the same sense `GrantChecks.locationGranted()` uses: fine or coarse, **and**
     * background on Android 10 and later. Onboarding grants fine first and then opens this very page for
     * background, so a check that stopped at fine would say "we hold the grant" and slam the gate over setup
     * (Antigravity's re-review of #813).
     */
    /**
     * Part 2 of osra-security#29: which of the sibling special accesses we hold **right now**. A page for one we do
     * not hold is the parent granting it, so it is never a protection screen — this is the reader behind
     * `TamperScreenPolicy.ourSpecialAccess`.
     */
    private fun specialAccessHeld(): Set<TamperScreenPolicy.SpecialAccess> {
        val held = mutableSetOf<TamperScreenPolicy.SpecialAccess>()
        if (android.provider.Settings.canDrawOverlays(this)) held += TamperScreenPolicy.SpecialAccess.OVERLAY
        val appOps = getSystemService(android.app.AppOpsManager::class.java)
        if (appOps != null) {
            val mode = appOps.checkOpNoThrow(
                android.app.AppOpsManager.OPSTR_GET_USAGE_STATS,
                android.os.Process.myUid(),
                packageName,
            )
            if (mode == android.app.AppOpsManager.MODE_ALLOWED) held += TamperScreenPolicy.SpecialAccess.USAGE
        }
        val listeners = androidx.core.app.NotificationManagerCompat.getEnabledListenerPackages(this)
        if (listeners.contains(packageName)) held += TamperScreenPolicy.SpecialAccess.NOTIFICATIONS
        if (com.familyshield.agent.vpn.VpnState.isEnabled(this)) held += TamperScreenPolicy.SpecialAccess.VPN
        if (com.familyshield.agent.setup.BatterySwitchPolicy.settingGiven(this)) held += TamperScreenPolicy.SpecialAccess.BATTERY
        return held
    }

    private fun locationGrantedNow(): Boolean {
        val fine = ContextCompat.checkSelfPermission(this, android.Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        val coarse = ContextCompat.checkSelfPermission(this, android.Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
        if (!fine && !coarse) return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return true
        return ContextCompat.checkSelfPermission(this, android.Manifest.permission.ACCESS_BACKGROUND_LOCATION) == PackageManager.PERMISSION_GRANTED
    }

    /** #734: when the ring screen was last brought back, on the monotonic clock (#802, Claude's V1). */
    private var lastRingRestoreMs = 0L

    /** #734 / #802 V2: the one delayed re-check at the end of the debounce, if one is pending. */
    private var ringRecheck: Runnable? = null
    private val ringRecheckHandler = android.os.Handler(android.os.Looper.getMainLooper())

    private enum class ShadePulse { STATE, LATE, TAIL, FINAL, CONTENT }

    private var shadeRecheck: Runnable? = null
    private var shadeLateRecheck: Runnable? = null
    private var shadeTailRecheck: Runnable? = null
    private var shadeFinalRecheck: Runnable? = null
    private var shadeContentRecheck: Runnable? = null
    /** #741 AL01 follow-up: the state-checked dismissals after the FINAL pulse; see [scheduleShadeFollowUp]. */
    private var shadeFollowUp: Runnable? = null
    private var shadeFollowUps = 0
    /** #741 AL01 E06: panel re-syncs in this shade episode and the pending dismiss; see [ShadePolicy.shouldResyncShade]. */
    private var shadeResyncs = 0
    private var shadeHomeFallbacks = 0
    private var shadeDialogHomeCloses = 0
    private var shadeResyncDismiss: Runnable? = null
    private var shadeDialogCheck: Runnable? = null
    private var shadePostHomeRecheck1: Runnable? = null
    private var shadePostHomeRecheck2: Runnable? = null
    private var shadePostHomeRecheck3: Runnable? = null
    @Volatile private var e06HomeSentAtElapsedMs = 0L
    @Volatile private var e06LauncherSeenAtElapsedMs = 0L
    @Volatile private var e06HomeFallbackCount = 0
    @Volatile private var e06ResyncExpandCount = 0
    /** #741 AL01 E06: the last shade decisions, main thread only; read by [shadeTraceForTest]. */
    private val shadeTrace = ArrayDeque<String>()
    @Volatile private var shadeTraceSnapshot = ""
    /**
     * #741 AL01 E06 / osra-security#161: debug-only, test-opted-in structured trace buffer.
     * Kept disabled in release builds via [BuildConfig.DEBUG] and off until enabled by E06's
     * try/finally hook; every call site checks `BuildConfig.DEBUG && e06TraceBuffer.isEnabled()`
     * before evaluating any argument. When enabled under instrumentation, post-call IPC reads add
     * work between callbacks (timing neutrality is NOT claimed while enabled).
     */
    private val e06TraceBuffer = E06ShadeDiagnostics.HeadTailTraceBuffer()
    /** #741 AL01 E06: LockActivity's focus loss starts the follow-up chain; focus regain closes the episode. */
    private val lockFocus = LockFocusWatcher(
        onFocusLost = { startShadeFollowUpOnLockFocusLoss() },
        onFocusGained = { resetShadeEpisodeOnLockFocusGained() },
    )
    private var ringWindowExpiry: Runnable? = null

    /** osra-security#7: the window the gate was last opened over; a state change from any other is a new screen. */
    private var guardedWindowId = -1
    /** Issue #1576: the screen/package last guarded, used only for the short post-goHome teardown settle window. */
    private var guardedScreen: TamperScreen = TamperScreen.NONE
    private var guardedPackage: String? = null
    /**
     * #802 V5 (Claude): the class of the last state change **per package**. A single pair was overwritten by
     * whichever package spoke last — the keyboard when a parent taps the PIN field — after which
     * `isRingScreen` saw a foreign class, and the ring screen was raised over the PIN gate it must never cover.
     *
     * Antigravity's Flip4 pass (#817) closed the same hole on the special-access pages: a global pair was also
     * erased by the search keyboard, so `classify()` saw no class at all while the child typed in Search. This is
     * now the only copy, and `classify()` reads it by the foreground package.
     */
    private val lastClassByPkg = HashMap<String, String>()
    private val dialerCheck = Runnable { lookAgain() }
    private val sosHoldOver = Runnable { lookAgain() }

    /** A look fell on a dark or locked phone. It is made when the child uses the phone again. */
    private var lookWhenUnlocked = false
    private val sosOpenedCheck = Runnable { checkSosOpened() }
    private val sosLeftCheck = Runnable { checkSosLeft() }

    /**
     * Issue #175: bounded re-raises of the lock overlay for a PiP / split screen state the platform may
     * refuse to change; resets when the visible window state changes (see [WindowSnapshot.signature]).
     */
    private val lockRetryBudget = OverlayRetryBudget()

    /** One `block_bypass` alert per app per ten minutes, shared by the window path and the call path (#449). */
    private val bypassFloor = BypassAlertFloor()

    /**
     * Issue #175 (reopened): the block overlay's own rule. In the normal layout a blocked app that comes
     * back on top (the Meet call screen) is sent Home and covered again every time, a second apart; in
     * PiP and split screen two raises, then one `tamper` alert to the parent.
     */
    private val blockRaisePolicy = BlockRaisePolicy(floor = bypassFloor)

    /** Issue #175: the cover over a blocked PiP window, which stays above the block screen otherwise. */
    private val pipCover by lazy { PipCoverOverlay(this) }
    /** osra-security#7: the cover over a protection screen that shares the screen ([GuardCoverPolicy]). */
    private val guardCover by lazy { PipCoverOverlay(this) }
    private var guardCoverBounds: WindowBounds? = null

    /**
     * Issue #1236 (gated behind [com.familyshield.agent.ui.theme.ChildUxFlags.miuiLockBackstopEnabled]):
     * full-screen `TYPE_ACCESSIBILITY_OVERLAY` backstop covers when MIUI silently aborts
     * Lock/Block/Guard Activity starts past their retry budgets.
     */
    private val lockBackstopCover by lazy { PipCoverOverlay(this) }
    private val blockBackstopCover by lazy { PipCoverOverlay(this) }
    private val guardBackstopCover by lazy { PipCoverOverlay(this) }
    private val guardRetryBudget = OverlayRetryBudget()
    private var blockBackstopActive = false

    /** #1717: bounded teardown of a matched Settings/MIUI task after `TamperGuardTaskActivity.goHome()`. */
    private var settingsTeardownState: SettingsTaskTeardownPolicy.State? = null
    private var settingsTeardownCoverView: android.view.View? = null
    private var settingsTeardownStepRunnable: Runnable? = null
    private var settingsTeardownDeadlineRunnable: Runnable? = null
    private var settingsTeardownCoverReleaseRunnable: Runnable? = null

    /** Issue #460: the fallback that raises the deferred block screen when no launcher event arrives. */
    private val main = android.os.Handler(android.os.Looper.getMainLooper())
    private val deferredRaise = Runnable { raiseDeferredIfDue() }

    /** #741 AB01/AB05: the raise to check once, as package and monotonic time ([raiseAgainIfLost]). */
    private var raiseToCheck: Pair<String, Long>? = null
    private val raiseCheck = Runnable { raiseAgainIfLost() }

    /** #741 AB01: the app only an event names, since when (monotonic), and the reads so far ([LateEventRead]). */
    private class LateEvent(val pkg: String, val sinceMs: Long, var reads: Int = 0)
    private var lateEvent: LateEvent? = null
    private val lateEventRead = Runnable { readLateEventAgain() }

    /** Set by an instrumented test only, to stand for an Android that names no window. */
    private var snapshotForTest: ((WindowSnapshot) -> WindowSnapshot)? = null

    /** osra-security#186: numbers our own Home decisions in the block trace. */
    private var homeSeq = 0

    private fun effectiveLockMode(): String =
        BedtimeLockOverrideStore.resolveEffectiveMode(
            context = this,
            rules = rules,
            settings = settings,
            consent = consentState,
            setupIncompleteOverride = requiredGrantsIncompleteForPairedDevice(),
        )

    private fun isEffectiveLockActive(): Boolean =
        LockEnforcementPolicy.isLockingMode(effectiveLockMode())

    /** Issue #444 / osra-security#33 / osra-security#48: non-essential calls are blocked under app rules and active lock/pause/bedtime; essential packages stay exempt. */
    private val calls by lazy {
        CallEnforcer(
            this,
            isBlocked = {
                isNonEssentialBlocked(
                    isEssential = EssentialPackages.isEssential(it, packageFacts),
                    lockedOrRuleBlocked = isEffectiveLockActive() || LockState.isActive(this) || rules.evaluate(it) != RuleRepository.Decision.ALLOW,
                )
            },
            isEssential = { EssentialPackages.isEssential(it, packageFacts) },
            floor = bypassFloor,
        )
    }

    /** Issue #444 C4 / #1445: a rule sync may have changed blocked apps or bedtime; reconcile media and bedtime lock on main thread. */
    private val rulesChanged: () -> Unit = {
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            media.onRulesChanged()
            syncBedtimeLock()
            scheduleBedtimeBoundaryTick()
        }
    }

    /** Issue #444 C4 / osra-security#33 / osra-security#48 / #1183: non-essential media sessions also pause while locked, paused, or in bedtime. */
    private val media by lazy {
        MediaEnforcer(
            this,
            isBlocked = {
                isNonEssentialBlocked(
                    isEssential = EssentialPackages.isEssential(it, packageFacts),
                    lockedOrRuleBlocked = isEffectiveLockActive() || LockState.isActive(this) || rules.evaluate(it) != RuleRepository.Decision.ALLOW,
                ) ||
                    com.familyshield.agent.enforcement.LockForceClosePolicy.shouldPauseMediaUnderLock(
                        enabled = com.familyshield.agent.enforcement.LockForceCloseFlags.enabled,
                        mode = LockState.mode(this),
                        pkg = it,
                        ownPackage = packageName,
                        alwaysAllowedPackages = rules.cachedRules()?.alwaysAllowedApps?.toSet().orEmpty(),
                        facts = packageFacts,
                    )
            },
        )
    }

    /** Issue #132: log a refused start once per reason, not once per 60 s accessibility event. */
    private var loggedStartDecision: LocationStartPolicy.Decision? = null

    /** Issue #83 review F1: the dialer/system flags are cached for the hot path, so refresh on package changes. */
    private val packageChangeReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: android.content.Context?, intent: Intent?) {
            packageFacts.refresh()
            // #1066 A: since Android 8 a manifest receiver does not get PACKAGE_ADDED, so this runtime
            // registration is the path that makes the install alert actually fire. It goes through the
            // same delivery object as the catch-up, so one install cannot be checked two ways.
            if (intent?.action != Intent.ACTION_PACKAGE_ADDED) return
            val packageId = intent.data?.schemeSpecificPart ?: return
            val replacing = intent.getBooleanExtra(Intent.EXTRA_REPLACING, false)
            serviceScope.launch {
                InstallAlertDelivery(applicationContext, api, settings).deliverFromBroadcast(packageId, replacing)
            }
        }
    }

    /** #830 row 5 / #1445: periodic local foreground heartbeat while interactive; also reconciles bedtime lock state. */
    private val foregroundHeartbeat = object : Runnable {
        override fun run() {
            val interactive = runCatching {
                getSystemService(android.os.PowerManager::class.java)?.isInteractive ?: false
            }.getOrDefault(false)
            if (!interactive) return
            usage.recordActiveHeartbeat(System.currentTimeMillis())
            syncBedtimeLock()
            main.postDelayed(this, FOREGROUND_HEARTBEAT_MS)
        }
    }

    /** #1445: exact boundary timer for scheduled bedtime start/end transitions even when the child makes no taps. */
    private val bedtimeBoundaryTick = Runnable {
        syncBedtimeLock()
        scheduleBedtimeBoundaryTick()
    }

    private fun scheduleBedtimeBoundaryTick() {
        main.removeCallbacks(bedtimeBoundaryTick)
        val delayMs = BedtimeLockPolicy.millisUntilNextBoundary(
            rules.cachedRules(),
            java.time.ZonedDateTime.now(),
        ) ?: return
        main.postDelayed(bedtimeBoundaryTick, delayMs)
    }

    private fun syncBedtimeLock() {
        val mode = effectiveLockMode()
        if (LockEnforcementPolicy.isLockingMode(mode)) {
            if (mode == BedtimeLockPolicy.MODE_BEDTIME) {
                media.onRulesChanged()
                if (!com.familyshield.agent.commands.LockActivity.isShowing) {
                    onUserPresentLockCheck()
                }
            }
            return
        }
        // Bedtime ended (or rules/consent/unlock cleared it) while LockActivity is still visible: dismiss cleanly.
        if (com.familyshield.agent.commands.LockActivity.isShowing) {
            runCatching {
                startActivity(
                    Intent(this, com.familyshield.agent.commands.LockActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        .putExtra(
                            com.familyshield.agent.commands.LockActivity.EXTRA_MODE,
                            com.familyshield.agent.commands.LockActivity.MODE_DISMISS,
                        ),
                )
            }
        }
    }

    private fun scheduleForegroundHeartbeat() {
        main.removeCallbacks(foregroundHeartbeat)
        main.postDelayed(foregroundHeartbeat, FOREGROUND_HEARTBEAT_MS)
    }

    private val screenStateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: android.content.Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_SCREEN_OFF -> {
                    com.familyshield.agent.setup.BatteryWayOut.closePages()
                    main.removeCallbacks(foregroundHeartbeat)
                    serviceScope.launch { usage.onScreenOff(System.currentTimeMillis()) }
                    FilterVpnService.flushIfRunning(this@AccessibilityMonitorService)
                }
                Intent.ACTION_SCREEN_ON -> {
                    scheduleForegroundHeartbeat()
                    syncBedtimeLock()
                    scheduleBedtimeBoundaryTick()
                    lookAgainAfterDark()
                }
                Intent.ACTION_USER_PRESENT -> {
                    scheduleForegroundHeartbeat()
                    // osra-security#95 / #1445: re-arm lock/bedtime enforcement after keyguard dismissal so
                    // LockActivity appears immediately even when the revealed window is Child Home or emits no new event.
                    onUserPresentLockCheck()
                    lookAgainAfterDark()
                    evaluateLocationOffState(launchIfOff = !waitsForSosAfterDark())
                    scheduleBedtimeBoundaryTick()
                    ChildUpdateSchedule.resumePending(applicationContext)
                }
                Intent.ACTION_TIME_CHANGED,
                Intent.ACTION_TIMEZONE_CHANGED,
                -> {
                    syncBedtimeLock()
                    scheduleBedtimeBoundaryTick()
                }
            }
        }
    }

    private val filterRecoveryCovers = mutableMapOf<WindowBounds, PipCoverOverlay>()
    private val locationOffCovers = mutableMapOf<WindowBounds, PipCoverOverlay>()
    @Volatile private var lastLocationOffReraiseMs: Long? = null

    /** #1438: the page our button opened has had its time, and no event may come any more. */
    private val locationPageRecheck = Runnable {
        windowSnapshot().let { enforceLocationOffBlock(it, it.activePackage, null) }
    }

    private val locationModeReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: android.content.Context?, intent: Intent?) {
            val action = intent?.action ?: return
            if (action == android.location.LocationManager.MODE_CHANGED_ACTION ||
                action == android.location.LocationManager.PROVIDERS_CHANGED_ACTION
            ) {
                evaluateLocationOffState(launchIfOff = true)
            }
        }
    }

    private val filterLossReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: android.content.Context?, intent: Intent?) {
            if (intent?.action == VpnState.ACTION_FILTER_LOSS_CHANGED) refreshFilterRecovery()
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        // Flip4, 11 Dec: a page a blocked category lists by path (reddit.com/r/lgbt) is left with Back, then Home
        // if Back did not leave it; the guard has already reported the attempt to the parent.
        searches.onAddressRead = { _, address ->
            leaveBlockedPage(urlGuard.check(address))
        }
        searches.onForegroundPageRead = { address -> siteVisits.observe(address) }
        // Issue #231 review: this callback is the system telling us it has bound the service, so it
        // is the authoritative "accessibility is running" for EnforceabilityPolicy — not the
        // ENABLED_ACCESSIBILITY_SERVICES setting, which stays true while the service is not alive.
        // #1726 follow-up (Fable): pair `isRunning = true` with consuming the reported off instant
        // under `TamperState.withAccessibilityRecoveryLock` so a concurrent off POST cannot see
        // `isRunning == false` after this consume ran and strand the "back on" update.
        val reportedOffAtMs = TamperState.withAccessibilityRecoveryLock {
            isRunning = true
            TamperState.consumeAccessibilityOffReportedAt(this)
        }
        // #1580: release-safe bind diagnostics (flags + rebind + elapsed uptime, no IDs or content; lazy clock init).
        val bindNum = bindCount.incrementAndGet()
        val nowElapsed = runCatching { android.os.SystemClock.elapsedRealtime() }.getOrDefault(0L)
        val firstElapsed = firstBindElapsedMs ?: nowElapsed.also { firstBindElapsedMs = it }
        val flags = runCatching { serviceInfo?.flags ?: 0 }.getOrDefault(0)
        val hasRetrieveWindows = (flags and android.accessibilityservice.AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS) != 0
        val hasReportViewIds = (flags and android.accessibilityservice.AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS) != 0
        Log.i(
            TAG,
            "service_connected rebind=${bindNum > 1} bind_count=$bindNum " +
                "retrieveInteractiveWindows=$hasRetrieveWindows reportViewIds=$hasReportViewIds " +
                "since_first_bind_ms=${(nowElapsed - firstElapsed).coerceAtLeast(0L)}",
        )
        // Back on (#1706): record rebind instant; cancel pending delayed unbind work ONLY when the
        // rebind came inside the 10 s grace window (never cancel a real off alert retrying offline
        // or delayed by Doze). If an off alert was reported for this episode, emit one calm "back on"
        // update + immediate telemetry so the parent's capability status clears right away.
        val reboundAtMs = System.currentTimeMillis()
        val disabledAtMs = TamperState.accessibilityDisabledAtMs(this)
        TamperState.setAccessibilityReboundAt(this, reboundAtMs)
        if (com.familyshield.agent.security.AccessibilityRecoveryPolicy.shouldCancelPendingOnRebind(disabledAtMs, reboundAtMs)) {
            TamperState.consumePendingAccessibilityOffWorkName(this)?.let { pendingWork ->
                runCatching { androidx.work.WorkManager.getInstance(this).cancelUniqueWork(pendingWork) }
            }
        }
        TamperState.setAccessibilityDisabledAt(this, 0L)
        if (com.familyshield.agent.security.AccessibilityRecoveryPolicy.shouldSendRestoredUpdate(
                paired = settings.isManagedWhenAlreadyActiveSync(),
                reportedOffAtMs = reportedOffAtMs,
            )
        ) {
            runCatching {
                TamperAlertWorker.enqueue(
                    context = this,
                    type = TamperAlertWorker.TYPE_ACCESSIBILITY_RESTORED,
                    eventAtMs = reportedOffAtMs,
                )
                androidx.work.WorkManager.getInstance(this).enqueueUniqueWork(
                    "telemetry_accessibility_restored",
                    androidx.work.ExistingWorkPolicy.REPLACE,
                    androidx.work.OneTimeWorkRequestBuilder<com.familyshield.agent.telemetry.TelemetryWorker>().build(),
                )
            }.onFailure { Log.w(TAG, "could not enqueue accessibility-restored update (#1706)", it) }
        }
        // U2b: the poll compares the last observation with the current one, so a bind has to record "on" — without
        // it a re-enable never clears the state and the next unbind is silent.
        serviceScope.launch { runCatching { settings.recordAccessibilityEnabled(true) } }
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_PACKAGE_ADDED)
            addAction(Intent.ACTION_PACKAGE_REPLACED)
            addAction(Intent.ACTION_PACKAGE_REMOVED)
            addDataScheme("package")
        }
        runCatching { registerReceiver(packageChangeReceiver, filter) }
        val screenFilter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_USER_PRESENT)
            addAction(Intent.ACTION_TIME_CHANGED)
            addAction(Intent.ACTION_TIMEZONE_CHANGED)
        }
        runCatching { registerReceiver(screenStateReceiver, screenFilter) }
        val interactiveNow = runCatching {
            getSystemService(android.os.PowerManager::class.java)?.isInteractive ?: false
        }.getOrDefault(false)
        if (interactiveNow) scheduleForegroundHeartbeat()
        ContextCompat.registerReceiver(
            this,
            filterLossReceiver,
            IntentFilter(VpnState.ACTION_FILTER_LOSS_CHANGED),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        runCatching {
            val locationFilter = IntentFilter().apply {
                addAction(android.location.LocationManager.MODE_CHANGED_ACTION)
                addAction(android.location.LocationManager.PROVIDERS_CHANGED_ACTION)
            }
            ContextCompat.registerReceiver(
                this,
                locationModeReceiver,
                locationFilter,
                ContextCompat.RECEIVER_EXPORTED,
            )
        }
        evaluateLocationOffState(launchIfOff = true)
        refreshFilterRecovery()
        // Issue #1174 / osra-security#80: evaluate setup completion once on connect so upgraded
        // already-complete devices latch immediately and incomplete paired phones emit one alert.
        requiredGrantsIncompleteForPairedDevice()
        calls.onConnected()
        media.onConnected()
        bindRingWindowCallbacks(
            scheduler = object : IncomingRingWindow.Scheduler {
                override fun schedule(delayMs: Long, action: () -> Unit) {
                    ringWindowExpiry?.let { ringRecheckHandler.removeCallbacks(it) }
                    val task = Runnable {
                        ringWindowExpiry = null
                        action()
                    }
                    ringWindowExpiry = task
                    ringRecheckHandler.postDelayed(task, delayMs.coerceAtLeast(0L))
                }

                override fun cancel() {
                    ringWindowExpiry?.let { ringRecheckHandler.removeCallbacks(it) }
                    ringWindowExpiry = null
                }
            },
            onClosed = {
                ringRecheckHandler.post { collapseShadeAfterRingEnded() }
            },
        )
        rules.addRulesChangedListener(rulesChanged)
        runCatching { application.registerActivityLifecycleCallbacks(lockFocus) }
        activeInstance = this
        // A bind after USER_PRESENT missed the broadcast; run the same keyguard-gated check once now.
        onUserPresentLockCheck()
        scheduleBedtimeBoundaryTick()
    }

    override fun onUnbind(intent: Intent?): Boolean {
        // Called when the system is about to unbind (the user turned the service off, or it was
        // replaced); onDestroy follows, but the command poll must see the service as gone at once.
        if (activeInstance === this) activeInstance = null
        cancelLeftLockLook()
        if (BuildConfig.DEBUG) e06TraceBuffer.disableAndReset()
        if (BuildConfig.DEBUG) {
            e06HomeSentAtElapsedMs = 0L
            e06LauncherSeenAtElapsedMs = 0L
        }
        TamperState.withAccessibilityRecoveryLock { isRunning = false }
        // osra-security#29, second half (the Flip4 AS02 row): the poll hears about this in up to 60 s, and not at
        // all when the location grant is off — which is exactly the phone where the child turned accessibility
        // off to stop blocking. Tell the parent now, through the worker so it retries offline.
        val unboundAt = System.currentTimeMillis()
        // Antigravity's fix on osra-security#29: stamp the moment synchronously, so the poll (which may run first on
        // reconnect) and this alert share one dedupe key instead of paging twice.
        TamperState.setAccessibilityDisabledAt(this, unboundAt)
        TamperState.setAccessibilityReboundAt(this, 0L)
        // U2a (Antigravity): a parent who turned accessibility off inside the PIN's grace window, or a phone that
        // was never paired, must not produce a critical alert — that is the parent's own action.
        if (com.familyshield.agent.receivers.AccessibilityOffPolicy.shouldTellParent(
                paired = settings.isManagedWhenAlreadyActiveSync(),
                graceUntilMs = TamperState.graceUntil(this),
                nowMs = unboundAt,
            )
        ) {
            // U2b: the state the poll reads is now written inside the worker, before its POST. Doing it here on a
            // scope that onDestroy() cancels was a race that could drop both writes and let the poll repeat it.
            val bindingState = com.familyshield.agent.setup.MiuiAccessibilityRecoveryPolicy.readBindingState(this)
            val delaySeconds = com.familyshield.agent.security.AccessibilityRecoveryPolicy.unbindAlertDelaySeconds(bindingState)
            if (delaySeconds != null) {
                val isEnabledButNotBound = bindingState == com.familyshield.agent.setup.AccessibilityBindingState.ENABLED_BUT_NOT_BOUND
                val recheckBeforeSend = com.familyshield.agent.security.AccessibilityRecoveryPolicy.requiresRecheckBeforeSend(bindingState)
                val accessibilityState = if (isEnabledButNotBound) {
                    com.familyshield.agent.setup.MiuiAccessibilityRecoveryPolicy.ACCESSIBILITY_STATE_ENABLED_BUT_NOT_BOUND
                } else {
                    ""
                }
                val recoveryRoute = if (isEnabledButNotBound) {
                    com.familyshield.agent.setup.MiuiAccessibilityRecoveryPolicy.recoveryRouteForDevice(this, bindingState)
                } else {
                    ""
                }
                runCatching {
                    if (delaySeconds > 0L) {
                        TamperAlertWorker.enqueue(
                            this,
                            TamperAlertWorker.TYPE_ACCESSIBILITY_OFF,
                            detail = "The OSRA accessibility service was turned off on this device",
                            eventAtMs = unboundAt,
                            accessibilityState = accessibilityState,
                            recoveryRoute = recoveryRoute,
                            initialDelaySeconds = delaySeconds,
                            recheckBeforeSend = recheckBeforeSend,
                        )
                        if (recheckBeforeSend) {
                            TamperState.setPendingAccessibilityOffWorkName(
                                this,
                                TamperAlertWorker.uniqueWorkName(TamperAlertWorker.TYPE_ACCESSIBILITY_OFF, unboundAt),
                            )
                        }
                    } else {
                        TamperAlertWorker.enqueueAndPostImmediately(
                            this,
                            TamperAlertWorker.TYPE_ACCESSIBILITY_OFF,
                            detail = "The OSRA accessibility service was turned off on this device",
                            eventAtMs = unboundAt,
                            accessibilityState = accessibilityState,
                            recoveryRoute = recoveryRoute,
                        )
                    }
                }.onFailure { Log.w(TAG, "could not enqueue the accessibility-off alert (#29)", it) }
            }
        }
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        runCatching { application.unregisterActivityLifecycleCallbacks(lockFocus) }
        lockFocus.close()
        if (activeInstance === this) {
            activeInstance = null
            searches.onForegroundPageRead = null
        }
        if (BuildConfig.DEBUG) e06TraceBuffer.disableAndReset()
        if (BuildConfig.DEBUG) {
            e06HomeSentAtElapsedMs = 0L
            e06LauncherSeenAtElapsedMs = 0L
        }
        TamperState.withAccessibilityRecoveryLock { isRunning = false }
        serviceScope.cancel()
        // #802 V2: no re-check outlives the service; a pending one would try to raise a screen from a dead
        // component.
        ringRecheck?.let { ringRecheckHandler.removeCallbacks(it) }
        ringRecheck = null
        shadeRecheck?.let { ringRecheckHandler.removeCallbacks(it) }
        shadeRecheck = null
        shadeLateRecheck?.let { ringRecheckHandler.removeCallbacks(it) }
        shadeLateRecheck = null
        shadeTailRecheck?.let { ringRecheckHandler.removeCallbacks(it) }
        shadeTailRecheck = null
        shadeFinalRecheck?.let { ringRecheckHandler.removeCallbacks(it) }
        shadeFinalRecheck = null
        shadeContentRecheck?.let { ringRecheckHandler.removeCallbacks(it) }
        shadeContentRecheck = null
        shadeFollowUp?.let { ringRecheckHandler.removeCallbacks(it) }
        shadeFollowUp = null
        main.removeCallbacks(dialerCheck)
        main.removeCallbacks(sosHoldOver)
        main.removeCallbacks(sosOpenedCheck)
        main.removeCallbacks(sosLeftCheck)
        shadeResyncDismiss?.let { ringRecheckHandler.removeCallbacks(it) }
        shadeResyncDismiss = null
        shadeDialogCheck?.let { ringRecheckHandler.removeCallbacks(it) }
        shadeDialogCheck = null
        cancelPostHomeLockRechecks()
        ringWindowExpiry?.let { ringRecheckHandler.removeCallbacks(it) }
        ringWindowExpiry = null
        IncomingRingWindow.unbindCallbacks()
        calls.onDestroy()
        media.onDestroy()
        rules.removeRulesChangedListener(rulesChanged)
        pipCover.remove()
        guardCover.remove()
        removeAllMiuiBackstopCovers()
        finishSettingsTaskTeardown(sendHome = false)
        removeSettingsTeardownCover()
        updateFilterRecoveryCovers(emptySet())
        updateLocationOffCovers(emptySet())
        // #460 review: a deferred raise posted inside the fallback window must not fire after the
        // service is gone — the child turning accessibility off is exactly when that window exists.
        cancelDeferredRaise()
        cancelLeftLockLook()
        main.removeCallbacks(foregroundHeartbeat)
        main.removeCallbacks(locationPageRecheck)
        main.removeCallbacks(bedtimeBoundaryTick)
        runCatching { unregisterReceiver(screenStateReceiver) }
        runCatching { unregisterReceiver(packageChangeReceiver) }
        runCatching { unregisterReceiver(filterLossReceiver) }
        runCatching { unregisterReceiver(locationModeReceiver) }
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // Issue #444: notification events carry calls only; they never feed the window logic below.
        // RuleRepository.evaluate already answers ALLOW for everything while consent is paused.
        if (event?.eventType == AccessibilityEvent.TYPE_NOTIFICATION_STATE_CHANGED) {
            calls.onNotification(event)
            media.onNotification(event)
            return
        }
        // osra-security#7: a window opened, closed, moved or resized (split screen, pop-up, freeform). It names no
        // package, and only the guard's cover needs it.
        if (event?.eventType == AccessibilityEvent.TYPE_WINDOWS_CHANGED) {
            coverSharedProtectionScreens()
            refreshFilterRecovery()
            return
        }
        // #1530: the launcher's own uninstall (MIUI / HyperOS and other makers delete without opening a system
        // window). #1815: TYPE_VIEW_CLICKED also feeds SearchCapture's O(1) submit/suggestion click signal
        // when a search draft is active (zero tree walk and immediate no-op when no draft is held).
        if (event?.eventType == AccessibilityEvent.TYPE_VIEW_LONG_CLICKED ||
            event?.eventType == AccessibilityEvent.TYPE_VIEW_CLICKED
        ) {
            onLauncherViewEvent(event)
            if (event.eventType == AccessibilityEvent.TYPE_VIEW_CLICKED &&
                settings.mayCollectSync(
                    consentCurrent = !consentState.isPaused(),
                    scopeStillCurrent = !settings.unlinkPendingSync(),
                )
            ) {
                val clickPkg = event.packageName?.toString()
                if (clickPkg != null && clickPkg != packageName) {
                    searches.onViewClicked(event, foregroundPackage = clickPkg)
                }
            }
            return
        }
        val eventPkg = event?.packageName?.toString() ?: return
        lastSeenMsByPkg[eventPkg] = event.eventTime
        calls.onEvent()
        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED &&
            ShadePolicy.shouldCollapse(
                locked = LockState.isActive(this) || isEffectiveLockActive(),
                packageName = eventPkg,
                className = event.className?.toString(),
                apiLevel = android.os.Build.VERSION.SDK_INT,
                callRinging = calls.isRinging(),
            )
        ) {
            val dismissed = performGlobalAction(GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE)
            val e06Gen = if (BuildConfig.DEBUG) e06TraceBuffer.currentGeneration() else 0L
            if (e06Gen != 0L) {
                recordE06DismissPostCall(
                    generation = e06Gen,
                    slot = E06ShadeDiagnostics.TraceSlot.TRIGGER_WINDOW_STATE,
                    locked = LockState.isActive(this) || isEffectiveLockActive(),
                    ringing = calls.isRinging(),
                    dismissed = dismissed,
                )
            }
            noteShade("trigger")
            if (shadeFollowUp == null) shadeFollowUps = 0
            scheduleShadeRecheck(delayMs = SHADE_RECHECK_MS, slot = ShadePulse.STATE)
            scheduleShadeRecheck(delayMs = SHADE_LATE_RECHECK_MS, slot = ShadePulse.LATE)
            // #741 AL01: on a loaded device SystemUI can still be settling the shade after 700 ms, and no
            // further event arrives, so the shade stayed over Lock. Two bounded tail pulses, no loop; each
            // does nothing once Lock has ended (ShadePolicy.shouldRecheck).
            scheduleShadeRecheck(delayMs = SHADE_TAIL_RECHECK_MS, slot = ShadePulse.TAIL)
            scheduleShadeRecheck(delayMs = SHADE_FINAL_RECHECK_MS, slot = ShadePulse.FINAL)
        }
        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED &&
            ShadePolicy.shouldCollapseOnContentChange(
                locked = LockState.isActive(this) || isEffectiveLockActive(),
                packageName = eventPkg,
                lastKnownClass = lastClassByPkg[eventPkg],
                apiLevel = android.os.Build.VERSION.SDK_INT,
                callRinging = calls.isRinging(),
            )
        ) {
            scheduleShadeRecheck(delayMs = SHADE_CONTENT_RECHECK_MS, slot = ShadePulse.CONTENT)
        }
        // #802 item 3 (Hydrogen): the window class is tracked and the ring check runs **before** the
        // own-package return below. Issue #1539: track the new state-change class **before**
        // coverSharedProtectionScreens() so a floating dialog (such as GrantPermissionsActivity over
        // PairingActivity) is never classified with a stale PermissionController management class.
        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            if (eventPkg == packageName) {
                OwnPages.nameToKeep(lastClassByPkg[eventPkg], event.className?.toString(), com.familyshield.agent.commands.LockActivity.isShowing)
                    ?.let { lastClassByPkg[eventPkg] = it }
            } else {
                event.className?.toString()?.let { lastClassByPkg[eventPkg] = it }
                if (eventPkg in com.familyshield.agent.location.LocationOffPolicy.LOCATION_SETTINGS_PACKAGES) {
                    com.familyshield.agent.location.LocationPageOpening.named(eventPkg, event.className?.toString(), event.eventTime)
                }
            }
            val nextSystemUi = ShadePolicy.nextSystemUiClass(
                current = lastClassByPkg[ShadePolicy.SHADE_PACKAGE],
                eventPkg = eventPkg,
                eventClass = event.className?.toString(),
            )
            if (nextSystemUi == null) {
                lastClassByPkg.remove(ShadePolicy.SHADE_PACKAGE)
            } else {
                lastClassByPkg[ShadePolicy.SHADE_PACKAGE] = nextSystemUi
            }
            if (eventPkg == ShadePolicy.SHADE_PACKAGE &&
                (LockState.isActive(this) || isEffectiveLockActive()) &&
                !SystemDialogPolicy.isExcludedSystemUiClass(event.className?.toString())
            ) {
                scheduleSystemDialogCheck()
            }
        }
        // osra-security#7: before the own-window return below, which our gate's events take.
        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED ||
            TamperScreenPolicy.mayHostProtectionScreen(eventPkg)
        ) coverSharedProtectionScreens()
        if (eventPkg == packageName) {
            // Issue #1236: OSRA's own Activity reached the foreground, so any MIUI backstop cover is unnecessary.
            removeAllMiuiBackstopCovers()
            // #1442 (Ahmed's rule 7410550983) + #284: every OSRA screen (Home, SOS, block, lock, PIN, ring)
            // counts toward the device's screen time on an unlocked screen, credited to the screen-on bucket
            // and never to the blocked app behind an overlay.
            usage.recordOwnScreen(System.currentTimeMillis())
            // #813 review (Claude): returning to OSRA ends any PermissionController visit, so a latch set during
            // onboarding must not survive it and hide the next real visit.
            permissionWindowLocationActive = null
            // #1539: returning to OSRA also ends any cached PermissionController class (e.g. setup-time
            // ManagePermissionsActivity), so a later GrantPermissionsActivity or TYPE_WINDOWS_CHANGED
            // cannot inherit the stale management class.
            clearPermissionControllerClasses()
            // A jump straight back into OSRA ends the Settings visit, so the latch goes with it. **No unit row
            // covers this line** (Claude's item 1 on #817): the pure rule's else-branch returns null for any package
            // that is not Settings, so a row there would pass with or without this assignment. A service-level test
            // is owed; until then this is a comment a reader can check, not a claim of coverage.
            specialAccessLatch = null
            restoreRingScreen(event, packageName)
            // osra-security#95: run lock enforcement for our own non-enforcement screens (e.g. Child Home
            // PairingActivity) before returning; LockEnforcementPolicy exempts LockActivity/PIN/Ring/SOS.
            enforceLockState(windowSnapshot(), packageName)
            if (leftLock.lookIsDue(lastClassByPkg[packageName], com.familyshield.agent.commands.LockActivity.isShowing)) {
                main.removeCallbacks(leftLockLook)
                main.postDelayed(leftLockLook, OwnPages.LOOK_AFTER_MS)
            }
            enforceLocationOffBlock(windowSnapshot(), packageName, event)
            return
        }
        // Issue #175: read every visible application window once per event. The active window alone
        // cannot name a PiP video or the blocked app in the other split pane, and #171's active-only
        // decision therefore never judged them.
        val snapshot = windowSnapshot()
        // Issue #165 (reopened): the event's package is a hint, not "the app in front". On the Flip4,
        // WM-Shell reports the Home transition under the framework package `android`; deciding from
        // that name answered BLOCK for a screen that is not an app and the overlay covered the launcher.
        val foreground = resolveForeground(event, eventPkg, snapshot)
        val fgCandidate = foreground ?: eventPkg
        if (BuildConfig.DEBUG && e06HomeSentAtElapsedMs != 0L && e06LauncherSeenAtElapsedMs == 0L &&
            fgCandidate in packageFacts.homePackages()
        ) {
            e06LauncherSeenAtElapsedMs = SystemClock.elapsedRealtime()
            val e06LauncherGen = e06TraceBuffer.currentGeneration()
            if (e06LauncherGen != 0L) {
                recordE06LauncherSeen(
                    generation = e06LauncherGen,
                    locked = isEffectiveLockActive(),
                    ringing = calls.isRinging(),
                )
            }
        }
        ensureLocationServiceRunning()
        // ADR-0010 §3: the protection guard runs even while consent is paused — a paused agent is
        // still an installed one, and the parent must still hear about an uninstall attempt.
        guardProtectionScreens(event, foreground)
        // #734: Home is not a way out of a ring. While the ring runs, anything that is not our own window
        // brings the ring screen back — its only exit is the parent PIN, and the alarm has no other stop.
        restoreRingScreen(event, foreground)
        // The lock is the safe direction: when the window in front cannot be named, the event package
        // is the only hint and the overlay must still come back (LockEnforcementPolicy decides).
        enforceLockState(snapshot, foreground ?: eventPkg)
        // ADR-0008 §3: consent withdrawn — the service keeps polling (to learn about a re-grant) but
        // records, captures and enforces nothing.
        if (consentState.isPaused()) {
            pipCover.remove()
            clearBlockBackstop()
            clearLockBackstop()
            updateFilterRecoveryCovers(emptySet())
            updateLocationOffCovers(emptySet())
            // #460 review: consent withdrawn inside the fallback window must not still show a block
            // screen — ADR-0008 §3 says a paused agent records, captures and enforces nothing.
            cancelDeferredRaise()
            social.onMonitoringPaused()
            return
        }
        if (enforceLocationOffBlock(snapshot, foreground, event)) {
            cancelDeferredRaise()
            return
        }
        if (enforceFilterRecovery(snapshot, foreground)) {
            cancelDeferredRaise()
            return
        }
        // Usage and social capture belong to the app actually in front; our own overlay and the
        // unresolved framework package are neither.
        if (foreground != null && foreground != packageName) {
            if (settings.mayCollectSync(
                    consentCurrent = !consentState.isPaused(),
                    scopeStillCurrent = !settings.unlinkPendingSync(),
                )
            ) {
                // Feature #2/#17: social/chat text capture for monitored apps (no-op elsewhere).
                social.onAccessibilityEvent(event, { rootInActiveWindow }, foregroundPackage = foreground)
                // #1305 item 4 / #1580: YouTube & web searches, passing the resolved foreground package
                // (matching SocialCapture above) and a matching-window fallback when rootInActiveWindow is
                // null or belongs to a foreign window (e.g. IME or MIUI overlay).
                searches.onAccessibilityEvent(
                    event = event,
                    root = { browserOrActiveRoot(event, foreground) },
                    foregroundPackage = foreground,
                )
            }
            if (foreground != eventPkg) Log.i(TAG, "event package $eventPkg, window in front $foreground (#165)")
            usage.recordForeground(foreground, System.currentTimeMillis())
        } else if (foreground == packageName) {
            // #284: the window in front is our own overlay (a block or time-limit screen) while the
            // event came from somewhere else. Close the blocked app's interval here too, or the time
            // the child spends reading "Daily limit reached" is charged to the app behind it.
            // #1442 (1499 fail 4): System UI ticks while OSRA is in front used to close the screen-time
            // interval here, freezing Child Home. Same rule as our own events: count it, never the app behind.
            usage.recordOwnScreen(System.currentTimeMillis())
        }
        // Issue #175: judge every visible application window, including one in the other split pane
        // or a PiP window over Home. This runs even when our own overlay is the active window, which
        // is exactly the split-screen case the child uses to keep the blocked app beside the lock.
        val homeSentNow = enforceVisibleBlocks(snapshot, foreground)
        // Issue #460: the launcher may be the Home we asked for, so the deferred block screen goes on
        // top of it. #741 AB01: never in the same event that just sent Home (that Home cannot have landed
        // yet), and only on the resolved foreground, not the event's package (a stale launcher event).
        if (!homeSentNow) advanceDeferredRaise(foreground, snapshot)
    }

    private fun refreshFilterRecovery() {
        // Issue #1174 (path 2): never show filter-lost recovery while initial required grants are incomplete.
        if (requiredGrantsIncompleteForPairedDevice() || !VpnState.isFilterLost(this, settings, consentState)) {
            updateFilterRecoveryCovers(emptySet())
            return
        }
        val snapshot = windowSnapshot()
        enforceFilterRecovery(snapshot, snapshot.activePackage)
    }

    private fun enforceFilterRecovery(snapshot: WindowSnapshot, foreground: String?): Boolean {
        if (requiredGrantsIncompleteForPairedDevice() ||
            !VpnState.isFilterLost(this, settings, consentState) ||
            isEffectiveLockActive() || Ringer.isRinging || SosActivity.isOpenOrOpening && !childLeftSos(snapshot) ||
            getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked == true
        ) {
            updateFilterRecoveryCovers(emptySet())
            return false
        }
        val ownConsentPending = VpnState.hasPendingOwnConsent()
        val presentation = FilterRecoveryPolicy.presentation(snapshot, foreground) { pkg ->
            pkg == packageName || EssentialPackages.isEssential(pkg, packageFacts) ||
                pkg == TamperScreenPolicy.VPN_DIALOG_PACKAGE && ownConsentPending
        }
        updateFilterRecoveryCovers(presentation.coveredWindows)
        presentation.blockedForeground?.let(blocker::showFilterRecovery)
        return presentation.blockedForeground != null || presentation.coveredWindows.isNotEmpty()
    }

    private fun updateFilterRecoveryCovers(bounds: Set<WindowBounds>) {
        (filterRecoveryCovers.keys - bounds).forEach { old -> filterRecoveryCovers.remove(old)?.remove() }
        bounds.forEach { target ->
            filterRecoveryCovers.getOrPut(target) { PipCoverOverlay(this) }.update(target)
        }
    }

    private fun updateLocationOffCovers(bounds: Set<WindowBounds>) {
        (locationOffCovers.keys - bounds).forEach { old -> locationOffCovers.remove(old)?.remove() }
        bounds.forEach { target ->
            locationOffCovers.getOrPut(target) { PipCoverOverlay(this) }.update(target)
        }
    }

    private fun evaluateLocationOffState(launchIfOff: Boolean) {
        val transition = com.familyshield.agent.location.LocationOffController.evaluate(
            context = applicationContext,
            paired = settings.isManagedToStartNewSync(),
            deviceId = settings.deviceIdSync(),
            consentPaused = consentState.isPaused(),
            launchBlockIfOff = launchIfOff,
        )
        if (transition is com.familyshield.agent.location.LocationOffPolicy.Transition.TurnedBackOn ||
            transition is com.familyshield.agent.location.LocationOffPolicy.Transition.StillOn ||
            transition is com.familyshield.agent.location.LocationOffPolicy.Transition.NotActive
        ) {
            updateLocationOffCovers(emptySet())
        }
    }

    private fun enforceLocationOffBlock(
        snapshot: WindowSnapshot,
        foreground: String?,
        event: AccessibilityEvent?,
    ): Boolean {
        evaluateLocationOffState(launchIfOff = false)
        if (!com.familyshield.agent.location.LocationOffState.isActive(this)) {
            updateLocationOffCovers(emptySet())
            return false
        }
        if (waitsForDialer(snapshot)) return false
        val keyguardLocked = runCatching {
            getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked == true
        }.getOrDefault(false)
        val active = snapshot.activePackage?.takeIf { it.isNotBlank() } ?: foreground
        val uptime = SystemClock.uptimeMillis()
        val pageLoadsForMs = com.familyshield.agent.location.LocationPageOpening.remainingMs(uptime)
        val load = com.familyshield.agent.location.LocationPageOpening.load(uptime)
        if (pageLoadsForMs > 0L) {
            main.removeCallbacks(locationPageRecheck)
            main.postDelayed(locationPageRecheck, pageLoadsForMs)
        }
        val inSettings = active in com.familyshield.agent.location.LocationOffPolicy.LOCATION_SETTINGS_PACKAGES
        val activeClass = if (inSettings && load == com.familyshield.agent.location.LocationOffPolicy.PageLoad.CLASS_UNKNOWN) {
            null
        } else {
            active?.let { lastClassByPkg[it] } ?: event?.className?.toString()
        }
        var windowTitle: CharSequence? = null
        val visibleTexts = if (inSettings) {
            val out = ArrayList<CharSequence?>()
            rootInActiveWindow?.let { root ->
                try {
                    windowTitle = runCatching { root.window?.title }.getOrNull()
                    collectTexts(root, out, 0)
                } finally {
                    runCatching { root.recycle() }
                }
            }
            out
        } else {
            emptyList()
        }
        val tamperScreen = if (visibleTexts.isNotEmpty() && active != null) {
            TamperScreenPolicy.classify(
                packageName = active,
                windowClass = activeClass,
                texts = visibleTexts,
                agentLabel = applicationInfo.loadLabel(packageManager)?.toString() ?: "OSRA",
                adminLabel = getString(com.familyshield.agent.R.string.app_name),
                agentPackage = packageName,
                ourAdminActive = deviceAdmin.isAdminActive(),
                agentServiceDescription = getString(com.familyshield.agent.R.string.accessibility_description),
            )
        } else {
            TamperScreen.NONE
        }
        // The page itself knows better than the remembered name, which can be the one of an older page of ours.
        val locationPage = com.familyshield.agent.location.LocationOffBlockActivity::class.java.name
        val rememberedOwn = lastClassByPkg[packageName]
        val ownClass = when {
            com.familyshield.agent.location.LocationOffBlockActivity.isOursInFront -> locationPage
            rememberedOwn != null && rememberedOwn != locationPage -> rememberedOwn
            // Another page of ours over it or beside it: then no name, or the location page's, would excuse that one.
            else -> com.familyshield.agent.enforcement.OwnPageInFront.otherThan(locationPage)
                ?: rememberedOwn
                ?: locationPage.takeIf { com.familyshield.agent.location.LocationOffBlockActivity.isShowing }
        }
        val presentation = com.familyshield.agent.location.LocationOffPolicy.presentation(
            locationOffActive = true,
            lockActive = LockState.isActive(this),
            ringing = Ringer.isRinging,
            keyguardLocked = keyguardLocked,
            protectedOwnScreenShowing = GuardGateState.showing || SosActivity.isOpenOrOpening && !childLeftSos(snapshot),
            snapshot = snapshot,
            fallbackPackage = foreground,
            activeWindowClass = activeClass,
            activeVisibleTexts = visibleTexts,
            tamperScreen = tamperScreen,
            ownPackage = packageName,
            ownWindowClass = ownClass,
            facts = packageFacts,
            activeWindowTitle = windowTitle,
            page = if (inSettings) com.familyshield.agent.location.LocationSettingsPage.of(this) else null,
            load = load,
            namedPage = com.familyshield.agent.location.LocationPageOpening.page,
        )
        updateLocationOffCovers(presentation.coveredWindows)
        if (presentation.shouldRaise) {
            val waitMs = com.familyshield.agent.location.LocationOffPolicy.reraiseInMs(uptime, lastLocationOffReraiseMs)
            if (waitMs > 0L) {
                // Too soon after the last time. Without another look the page would stay open until some event comes.
                main.removeCallbacks(locationPageRecheck)
                main.postDelayed(locationPageRecheck, waitMs)
            } else {
                lastLocationOffReraiseMs = uptime
                // Which rule decided, and for Android's own Settings the page's class. No other app's name and no text.
                val page = when {
                    inSettings -> com.familyshield.agent.location.LocationOffPolicy.simpleName(activeClass)
                    active.isNullOrBlank() -> "(no window)"
                    active == packageName -> {
                        val known = if (rememberedOwn == null) "none" else if (rememberedOwn == locationPage) "expected" else "other"
                        "(OSRA, name $known, visible ${com.familyshield.agent.location.LocationOffBlockActivity.isShowing})"
                    }
                    active in packageFacts.homePackages() -> "(home screen)"
                    else -> "(another app)"
                }
                Log.i(TAG, "location is off, block shown: ${presentation.reason}, page $load $page (#1438)")
                com.familyshield.agent.location.LocationOffController.launchBlockScreenIfAllowed(this)
            }
            return true
        }
        return presentation.coveredWindows.isNotEmpty()
    }

    /**
     * Issue #460: show the screen a blocked package gets, once it is time to show it.
     */
    private fun raiseBlockOrTimeLimit(pkg: String, blocked: Boolean, window: WindowReason? = null) {
        Log.i(BLOCK_TRACE_TAG, "raise") // osra-security#186: see the Home line in enforceVisibleBlocks
        // The policy owns the spacing (1 s); AppBlocker's own 2 s debounce would halve it.
        blocker.clearDebounce(pkg)
        media.onRaise(pkg) // #444 C4: pause the blocked app's media when its screen goes up
        // Issue #473: the screen names the window when one fired; a time limit and every other block
        // pass no window and keep the existing copy.
        if (blocked) blocker.showBlockScreen(pkg, window) else blocker.showTimeLimitScreen(pkg)
    }

    /**
     * SOS was tapped, but its screen is not up: it is opened once more, and never over a call, a ring or the dialer. Not
     * on a dark or locked phone either: the child may have switched the screen off, and SOS would light it up again.
     */
    private fun checkSosOpened() {
        val inCall = runCatching {
            getSystemService(android.telecom.TelecomManager::class.java)?.isInCall == true
        }.getOrDefault(false)
        val busy = isDarkOrLocked() || Ringer.isRinging || calls.isRinging() || inCall || shadeAudioModeNormal() == false ||
            LockEnforcementPolicy.isDialerInFront(windowSnapshot(), packageFacts)
        when (SosActivity.nextOpening(busy)) {
            com.familyshield.agent.sos.SosOpening.Next.DONE -> Unit
            com.familyshield.agent.sos.SosOpening.Next.LATER -> main.postDelayed(sosOpenedCheck, SOS_RECHECK_MS)
            com.familyshield.agent.sos.SosOpening.Next.OPEN -> runCatching {
                Log.i(TAG, "SOS opened once more")
                startActivity(
                    Intent(this, SosActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        .putExtra(SosActivity.EXTRA_REOPEN, true),
                )
            }.onFailure { Log.w(TAG, "SOS could not be opened once more", it) }
        }
    }

    /** Back would close an SOS screen that is opening, and Home would remove it, so neither is sent then. */
    private fun leaveBlockedPage(action: com.familyshield.agent.vpn.UrlCategoryGuard.Action): Boolean {
        val global = when (action) {
            com.familyshield.agent.vpn.UrlCategoryGuard.Action.NONE -> return false
            com.familyshield.agent.vpn.UrlCategoryGuard.Action.BACK -> GLOBAL_ACTION_BACK
            com.familyshield.agent.vpn.UrlCategoryGuard.Action.HOME -> GLOBAL_ACTION_HOME
        }
        if (!emergencyScreenOpen()) {
            performGlobalAction(global)
            showPageBlockedToast()
        }
        return true
    }

    /** SOS, or a dialer that was just opened from Lock: no block screen over it and no Home of ours. */
    private fun emergencyScreenOpen(): Boolean = SosActivity.isOpenOrOpening && !childLeftSos(windowSnapshot()) ||
        com.familyshield.agent.commands.LockActivity.dialerOpening.remainingMs(SystemClock.elapsedRealtime()) > 0L

    /**
     * An emergency screen keeps the block screen away. In SOS itself, or with a dialer opening, the raise is over.
     * But a countdown can run while the child is elsewhere, and between our Home and the home screen Android can
     * name no window. Then the raise stays, and is looked at again until SOS is back or the countdown is over.
     */
    private fun holdOrDropRaise() {
        if (!SosActivity.canBeLeftForAnotherApp ||
            com.familyshield.agent.commands.LockActivity.dialerOpening.remainingMs(SystemClock.elapsedRealtime()) > 0L
        ) {
            if (raiseToCheck != null) Log.i(BLOCK_TRACE_TAG, "check dropped")
            cancelDeferredRaise()
            return
        }
        if (blockRaisePolicy.pendingRaise() == null) return
        main.removeCallbacks(deferredRaise)
        main.postDelayed(deferredRaise, BlockRaisePolicy.HOME_RECHECK_MS)
    }

    /**
     * Issue #460: a launcher in front while a raise is deferred means the Home we asked for has landed,
     * so the block screen can go on top of it. Every event also advances the fallback, so a launcher
     * that reports nothing still gets the raise.
     */
    private fun advanceDeferredRaise(frontPackage: String?, snapshot: WindowSnapshot) {
        if (emergencyScreenOpen()) {
            holdOrDropRaise()
            return
        }
        val pendingPkg = blockRaisePolicy.pendingRaise()?.pkg ?: return
        // #741 AB01: while the blocked app still has a full-screen window our Home has not landed, and a
        // raise now would be buried by it. A launcher event queued from before the app opened used to
        // count as "Home landed". The fallback ticks own this case and are bounded (fallbackTick).
        if (fullScreenWindowOf(snapshot, pendingPkg)) return
        val launcherFront = frontPackage != null && packageFacts.homePackages().contains(frontPackage)
        val deferred = blockRaisePolicy.launcherFront(
            launcherFront = launcherFront,
            nowMs = System.currentTimeMillis(),
        ) ?: return
        main.removeCallbacks(deferredRaise)
        raiseDeferred(deferred)
    }

    /**
     * Issue #460 review: the fallback, which must not re-check the wall clock.
     *
     * The Runnable is always reposted for the latest pending raise, so when it runs it is due by
     * construction. Reading `now` again let a backwards clock step (NTP, or the user setting the time)
     * find `expired == false`, return without raising and post no retry — and with a launcher that
     * reports no event, that is the app staying blocked with no screen.
     */
    private fun raiseDeferredIfDue() {
        if (consentState.isPaused() || requiredGrantsIncompleteForPairedDevice()) {
            cancelDeferredRaise()
            return
        }
        if (emergencyScreenOpen()) {
            holdOrDropRaise()
            return
        }
        val pendingPkg = blockRaisePolicy.pendingRaise()?.pkg ?: return
        // #741 AB01: the blocked app still on screen means our Home has not landed; raising now would be
        // buried by it. Wait a bounded number of ticks (BlockRaisePolicy.fallbackTick), then raise anyway.
        val stillVisible = runCatching { fullScreenWindowOf(windowSnapshot(), pendingPkg) }.getOrDefault(false)
        when (val step = blockRaisePolicy.fallbackTick(pendingPkgStillVisible = stillVisible)) {
            is BlockRaisePolicy.FallbackStep.Raise -> raiseDeferred(step.raise)
            BlockRaisePolicy.FallbackStep.Wait -> {
                main.removeCallbacks(deferredRaise)
                main.postDelayed(deferredRaise, BlockRaisePolicy.HOME_RECHECK_MS)
            }
            BlockRaisePolicy.FallbackStep.Idle -> Unit
        }
    }

    /**
     * #741 AB01/AB05: a raise that followed our own Home. In the normal layout the spacing to the next Home
     * counts from now, and the screen is checked once in case that Home still lands on top of it.
     */
    private fun raiseDeferred(raise: BlockRaisePolicy.PendingRaise) {
        raiseBlockOrTimeLimit(raise.pkg, raise.blocked, raise.window)
        if (raise.layout != WindowLayout.NORMAL) return
        blockRaisePolicy.noteRaised(raise.pkg, System.currentTimeMillis(), SystemClock.elapsedRealtime())
        raiseToCheck = raise.pkg to SystemClock.elapsedRealtime()
        main.removeCallbacks(raiseCheck)
        main.postDelayed(raiseCheck, BlockRaiseCheckPolicy.CHECK_DELAY_MS)
    }

    private fun cancelRaiseCheck() {
        main.removeCallbacks(raiseCheck)
        raiseToCheck = null
    }

    /** #741 AB01: start the reads for [pkg]. Further events for it neither restart nor add to them. */
    private fun startLateEventReads(pkg: String) {
        if (lateEvent?.pkg == pkg) return
        endLateEventReads("replaced")
        lateEvent = LateEvent(pkg, SystemClock.elapsedRealtime())
        Log.i(BLOCK_TRACE_TAG, "hold start")
        main.postDelayed(lateEventRead, LateEventRead.READ_EVERY_MS)
    }

    /** Every end is logged with its reason, so no wait can end without a decision (Ahmed, osra-security#186). */
    private fun endLateEventReads(why: String) {
        main.removeCallbacks(lateEventRead)
        val late = lateEvent ?: return
        lateEvent = null
        Log.i(BLOCK_TRACE_TAG, "hold end=$why reads=${late.reads} after=${SystemClock.elapsedRealtime() - late.sinceMs}")
    }

    /** #741 AB01: one more read of the windows for a late event, and the decision it leads to. */
    private fun readLateEventAgain() {
        val late = lateEvent ?: return
        if (consentState.isPaused() || requiredGrantsIncompleteForPairedDevice() || emergencyScreenOpen()) {
            endLateEventReads("cancelled")
            return
        }
        // The window list is cached between events; the answer must be what is on screen now.
        if (android.os.Build.VERSION.SDK_INT >= 33) runCatching { clearCache() }
        val snapshot = windowSnapshot()
        late.reads++
        val result = LateEventRead.decide(snapshot, late.pkg, packageName, packageFacts.homePackages(), late.reads)
        if (result == LateEventRead.Result.READ_AGAIN) {
            main.postDelayed(lateEventRead, LateEventRead.READ_EVERY_MS)
            return
        }
        endLateEventReads(result.word)
        when (result) {
            LateEventRead.Result.NAMED, LateEventRead.Result.OTHER, LateEventRead.Result.UNREADABLE ->
                enforceVisibleBlocks(snapshot, snapshot.activePackage ?: late.pkg, windowsReadAgain = true)
            else -> Unit // our screen or the launcher is in front, and the running check stays
        }
    }

    /** #741 AB01/AB05: one check, one extra raise, no Home; [BlockRaiseCheckPolicy] holds every condition. */
    private fun raiseAgainIfLost() {
        val (pkg, raisedAtMs) = raiseToCheck ?: return
        val startedMs = SystemClock.elapsedRealtime()
        // The window list is cached between events; the answer must be what is on screen now.
        if (android.os.Build.VERSION.SDK_INT >= 33) runCatching { clearCache() }
        val snapshot = windowSnapshot()
        val verdict = rules.verdict(pkg)
        val check = BlockRaiseCheck(
            raisedAtMs = raisedAtMs,
            nowMs = SystemClock.elapsedRealtime(),
            launcherInFront = snapshot.layout == WindowLayout.NORMAL &&
                snapshot.activePackage in packageFacts.homePackages(),
            ownWindowShowing = snapshot.activePackage == packageName ||
                snapshot.windows.any { it.packageName == packageName },
            stillBlocked = verdict.decision != RuleRepository.Decision.ALLOW,
            consentPaused = consentState.isPaused(),
            paired = settings.isManagedWhenAlreadyActiveSync(),
            setupComplete = !requiredGrantsIncompleteForPairedDevice(),
            childLeftAtMs = BlockScreenExit.leftAtMs,
            screenOn = runCatching {
                getSystemService(android.os.PowerManager::class.java)?.isInteractive == true
            }.getOrDefault(false),
            keyguardLocked = getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked == true,
            sosShowing = emergencyScreenOpen(),
            inCall = calls.isRinging() || shadeAudioModeNormal() != true || runCatching {
                getSystemService(android.telecom.TelecomManager::class.java)?.isInCall == true
            }.getOrDefault(false),
            locked = LockActivity.isShowing || LockState.isActive(this) || isEffectiveLockActive(),
            ringing = Ringer.isRinging,
            askParentShowing = AskParentActivity.isShowing,
            parentPinShowing = GuardGateState.showing,
            filterRecoveryNeeded = VpnState.isFilterLost(this, settings, consentState),
            permissionPromptShowing = BlockRaiseCheckPolicy.isPermissionPrompt(snapshot.activePackage) ||
                snapshot.windows.any { BlockRaiseCheckPolicy.isPermissionPrompt(it.packageName) },
        )
        raiseToCheck = null // only now: until here it says that the home screen in front is our own
        // Timer delay and our own reading apart (Ahmed, osra-security#186): slow reads would be ours to fix.
        Log.i(BLOCK_TRACE_TAG, "check start=${startedMs - raisedAtMs} reads=${SystemClock.elapsedRealtime() - startedMs}")
        Log.i(BLOCK_TRACE_TAG, "check after=${check.nowMs - raisedAtMs}") // how late the timer ran
        if (check.nowMs - raisedAtMs > BlockRaiseCheckPolicy.CHECK_WINDOW_MS) Log.i(BLOCK_TRACE_TAG, "check late")
        if (!BlockRaiseCheckPolicy.shouldRaiseAgain(check)) return
        Log.i(BLOCK_TRACE_TAG, "raise again")
        blocker.raiseAgain(pkg, blocked = verdict.decision == RuleRepository.Decision.BLOCK, window = verdict.reason)
    }

    /** #741 AB01: [pkg] still has a full-screen (non-PiP) window, so a Home sent for it has not landed. */
    private fun fullScreenWindowOf(snapshot: WindowSnapshot, pkg: String): Boolean =
        snapshot.windows.any { it.packageName == pkg && !it.inPictureInPicture }

    /**
     * Issue #460 review: drop a deferred raise — consent is paused, or the service is going away.
     *
     * Without this the posted Runnable survived both: a consent withdrawn inside the fallback window
     * still showed a block screen (ADR-0008 §3 forbids it), and a service destroyed inside the window
     * raised after `onDestroy`.
     */
    private fun cancelDeferredRaise() {
        main.removeCallbacks(deferredRaise)
        blockRaisePolicy.clearPendingRaise()
        cancelRaiseCheck()
        endLateEventReads("cancelled")
    }

    /**
     * Issue #175: run the same [RuleRepository.evaluate] over every visible application package —
     * [EssentialPackages.blockCandidates] returns the active app first and then the rest. The first
     * non-ALLOW answer is handed to [blockRaisePolicy], which says whether to go Home, raise the
     * overlay again, or tell the parent the app stayed on screen. A blocked app in PiP is also covered
     * by [pipCover], because a PiP window stays above the block screen.
     *
     * Returns true when this call sent Home and deferred the raise, so the caller does not advance that
     * raise in the same event (#741 AB01: that Home cannot have landed yet).
     */
    private fun enforceVisibleBlocks(snapshot: WindowSnapshot, active: String?, windowsReadAgain: Boolean = false): Boolean {
        // Issue #1174: no app-block or routine enforcement until all required onboarding grants are done.
        if (requiredGrantsIncompleteForPairedDevice()) {
            pipCover.update(null)
            clearBlockBackstop()
            cancelDeferredRaise()
            return false
        }
        val sosShowing = emergencyScreenOpen()
        val found = VisibleBlockStep.decide(
            snapshot,
            active,
            evaluate = rules::verdict,
            isEssential = { EssentialPackages.isEssential(it, packageFacts) },
            policy = blockRaisePolicy,
            nowMs = System.currentTimeMillis(),
            sosShowing = sosShowing,
            elapsedMs = SystemClock.elapsedRealtime(),
            windowsReadAgain = windowsReadAgain,
        )
        if (found == null) {
            pipCover.update(null)
            clearBlockBackstop()
            if (sosShowing) holdOrDropRaise()
            return false
        }
        val (pkg, verdict, step) = found
        val decision = verdict.decision
        val layout = snapshot.layout
        val pipWindow = snapshot.windows.firstOrNull { it.inPictureInPicture && it.packageName == pkg }
        pipCover.update(pipWindow?.bounds)
        if (sosShowing) {
            // #1852 (Claude review): keep pipCover over any floating blocked PiP window while SOS
            // is showing, but never raise full-screen BlockActivity/backstop or send Home over SOS.
            clearBlockBackstop()
            holdOrDropRaise()
            return false
        }
        if (layout == WindowLayout.NORMAL && !step.raise) {
            // #741 AB01/AB05: a raise is pending for another app; show this one's name when it ends.
            blockRaisePolicy.retargetPending(pkg, decision == RuleRepository.Decision.BLOCK, verdict.reason)
                ?.let(media::onRaise) // #444 C4: the first app's media still pauses
        }
        if (step.readAgain) {
            startLateEventReads(pkg)
            return false
        }
        var homeDeferred = false
        // Asked again right before our own Home: SOS can be tapped while this event is being handled.
        if (step.goHome && emergencyScreenOpen()) {
            cancelDeferredRaise()
            return false
        }
        if (step.goHome) {
            endLateEventReads("replaced") // this Home is the decision
            // osra-security#186: the event-order trace needs our own Home decisions. Fixed words only, never a package.
            val source = if (snapshot.activePackage == active) "window" else "event"
            val seq = ++homeSeq
            Log.i(BLOCK_TRACE_TAG, "home seq=$seq source=$source pending=${blockRaisePolicy.pendingRaise() != null}")
            val accepted = performGlobalAction(GLOBAL_ACTION_HOME)
            Log.i(BLOCK_TRACE_TAG, "home seq=$seq accepted=$accepted")
        }
        if (step.raise) {
            if (pipWindow != null) dismissPictureInPicture(pkg)
            val blocked = decision == RuleRepository.Decision.BLOCK
            if (step.goHome) {
                // Issue #460: Home and startActivity are both asynchronous and nothing ordered them, so
                // the launcher landed on top of the block screen — 4 of 4 on the Flip4, and the child
                // saw no "blocked by your parent" screen at all. The raise now waits for the launcher's
                // own window event, with a fallback for launchers that never report one.
                blockRaisePolicy.noteHomeSent(pkg, blocked, System.currentTimeMillis(), verdict.reason, layout, SystemClock.elapsedRealtime())
                cancelRaiseCheck() // this Home gets its own raise, and that raise its own check
                homeDeferred = true
                main.removeCallbacks(deferredRaise)
                main.postDelayed(deferredRaise, BlockRaisePolicy.DEFAULT_HOME_FALLBACK_MS)
            } else {
                raiseBlockOrTimeLimit(pkg, blocked, verdict.reason)
            }
        }
        if (step.reportBypass) {
            Log.w(TAG, "block overlay: $pkg still visible in ${layout.name.lowercase()} after the raises; telling the parent (#175)")
            TamperAlertWorker.enqueueAndPostImmediately(
                this,
                TamperAlertWorker.TYPE_BLOCK_BYPASS,
                eventAtMs = step.episodeStartMs,
                app = pkg,
                layout = layout.name.lowercase(),
            )
        }
        val blockBackstop = com.familyshield.agent.setup.MiuiLaunchBackstopPolicy.decideBlockBypass(
            enabled = com.familyshield.agent.ui.theme.ChildUxFlags.miuiLockBackstopEnabled,
            manufacturer = android.os.Build.MANUFACTURER,
            reportBypass = step.reportBypass,
            alreadyCovering = blockBackstopActive,
        )
        blockBackstopActive = blockBackstop.showAccessibilityCover
        applyMiuiBackstop(
            cover = blockBackstopCover,
            surface = com.familyshield.agent.setup.MiuiBackstopSurface.BLOCK,
            decision = blockBackstop,
        )
        return homeDeferred
    }

    /**
     * Issue #175: best effort. Some PiP windows expose `ACTION_DISMISS` on their root; most do not,
     * which is why the cover exists. The result is logged so the hardware row can say which it was.
     */
    private fun dismissPictureInPicture(pkg: String) {
        for (window in runCatching { windows }.getOrNull().orEmpty()) {
            try {
                if (!runCatching { window.isInPictureInPictureMode }.getOrDefault(false)) continue
                val root = runCatching { window.root }.getOrNull() ?: continue
                try {
                    if (runCatching { root.packageName?.toString() }.getOrNull() != pkg) continue
                    val dismissed = runCatching { root.performAction(AccessibilityNodeInfo.ACTION_DISMISS) }.getOrDefault(false)
                    Log.i(TAG, "PiP dismiss for $pkg: ${if (dismissed) "accepted" else "not supported"} (#175)")
                } finally {
                    runCatching { root.recycle() }
                }
            } finally {
                runCatching { window.recycle() }
            }
        }
    }

    /**
     * Issue #175: the budget is per screen state ([WindowSnapshot.signature]), not per package. A
     * child who closes PiP or leaves split produces a new signature and gets a fresh attempt; a state
     * the platform refuses to change is logged once and then left alone instead of looping.
     */
    private fun allowOverlay(
        budget: OverlayRetryBudget,
        signature: String,
        layout: WindowLayout,
        what: String,
    ): RetryDecision = budget.attempt(signature).also { decision ->
        if (decision == RetryDecision.EXHAUSTED_ONCE) {
            Log.w(
                TAG,
                "$what overlay: retry budget exhausted in ${layout.name.lowercase()} " +
                    "[$signature] — the window state (picture-in-picture / split screen) did not " +
                    "change; not starting another overlay",
            )
        }
    }

    /**
     * Issue #165 (reopened): the package of the window actually in front, so a block decision is made
     * about the screen the child is looking at rather than about whoever emitted the event.
     *
     * Every event is resolved, because the event package is wrong in more than the Home case: a
     * content-change event from an app in the **background** names that app, and deciding from it
     * raised the overlay over whatever was really in front. Measured on the Flip4 during the reopened
     * run: the overlay's subtitle read `com.samsung.android.spay` while the dialer/launcher held focus,
     * and pressing Home from that overlay put the overlay back within two seconds. The active window
     * is the authority; the event's own source and then its package are only fallbacks, and none of
     * them is trusted when it names [EssentialPackages.FRAMEWORK_PACKAGE].
     *
     * Cost: reading the active window's root and the window list costs one binder call each per event,
     * and the service is configured for `typeWindowStateChanged|typeWindowContentChanged` at a 100 ms
     * throttle, so this is at most ten walks a second — the same order as the read [SocialCapture]
     * already does for a monitored app.
     */
    private fun resolveForeground(event: AccessibilityEvent, eventPkg: String, snapshot: WindowSnapshot): String? {
        val fromSnapshot = EssentialPackages.foregroundPackage(eventPkg, snapshot.activePackage)
        if (fromSnapshot != null) return fromSnapshot
        // The window list may not be available (some OEMs), but `event.source` can still name the
        // window the event came from. It is a fallback, never the authority.
        val source = runCatching { event.source }.getOrNull()
        val fromSource = runCatching { source?.packageName?.toString() }.getOrNull()
        runCatching { source?.recycle() }
        return EssentialPackages.foregroundPackage(eventPkg, fromSource)
    }

    /**
     * #1580: Returns an accessibility root belonging to [targetPkg] (caller recycles). Checks [rootInActiveWindow]
     * first; if absent or foreign (e.g. IME or MIUI system overlay), falls back to a matching `TYPE_APPLICATION`
     * window and finally to `event.source?.window?.root` when the event itself came from [targetPkg].
     */
    private fun browserOrActiveRoot(event: AccessibilityEvent, targetPkg: String): AccessibilityNodeInfo? {
        val active = runCatching { rootInActiveWindow }.getOrNull()
        if (active != null) {
            if (runCatching { active.packageName?.toString() }.getOrNull() == targetPkg) return active
            runCatching { active.recycle() }
        }
        var matched: AccessibilityNodeInfo? = null
        for (window in runCatching { windows }.getOrNull().orEmpty()) {
            try {
                if (matched == null && window.type == AccessibilityWindowInfo.TYPE_APPLICATION) {
                    val wRoot = runCatching { window.root }.getOrNull()
                    if (wRoot != null) {
                        if (runCatching { wRoot.packageName?.toString() }.getOrNull() == targetPkg) {
                            matched = wRoot
                        } else {
                            runCatching { wRoot.recycle() }
                        }
                    }
                }
            } finally {
                runCatching { window.recycle() }
            }
        }
        if (matched != null) return matched
        if (event.packageName?.toString() != targetPkg) return null
        val source = runCatching { event.source }.getOrNull() ?: return null
        val sourceWindow = try {
            runCatching { source.window }.getOrNull()
        } finally {
            runCatching { source.recycle() }
        } ?: return null
        val sourceRoot = try {
            runCatching { sourceWindow.root }.getOrNull()
        } finally {
            runCatching { sourceWindow.recycle() }
        } ?: return null
        if (runCatching { sourceRoot.packageName?.toString() }.getOrNull() == targetPkg) return sourceRoot
        runCatching { sourceRoot.recycle() }
        return null
    }

    /**
     * Issue #175: one snapshot of the windows the OS reports, taken once per event.
     *
     * `windows` is populated because the accessibility config requests `flagRetrieveInteractiveWindows`.
     * Only [AccessibilityWindowInfo.TYPE_APPLICATION] windows are application content; the IME,
     * system bars and the split divider are not block candidates.
     *
     * Every node and window obtained here is recycled — #175's second finding: `rootInActiveWindow`
     * was never recycled, and on API 26–32 every unrecycled [AccessibilityNodeInfo] is a native leak
     * in a service that can run this path ten times a second.
     */
    private fun windowSnapshot(): WindowSnapshot {
        var active: String? = null
        val activeRoot = runCatching { rootInActiveWindow }.getOrNull()
        if (activeRoot != null) {
            active = runCatching { activeRoot.packageName?.toString() }.getOrNull()
                ?.takeIf { it.isNotBlank() && it != EssentialPackages.FRAMEWORK_PACKAGE }
            runCatching { activeRoot.recycle() }
        }
        val visible = ArrayList<VisibleWindow>(4)
        // The `windows` read itself can fail if the service lost the flag; treat that as "no list"
        // and let the event-package fallback in resolveForeground do its job.
        for (window in runCatching { windows }.getOrNull().orEmpty()) {
            try {
                if (window.type == AccessibilityWindowInfo.TYPE_APPLICATION) {
                    val root = runCatching { window.root }.getOrNull()
                    val pkg = runCatching { root?.packageName?.toString() }.getOrNull()
                    runCatching { root?.recycle() }
                    if (!pkg.isNullOrBlank()) {
                        visible.add(
                            VisibleWindow(
                                packageName = pkg,
                                inPictureInPicture = runCatching { window.isInPictureInPictureMode }.getOrDefault(false),
                                bounds = runCatching {
                                    val r = android.graphics.Rect()
                                    window.getBoundsInScreen(r)
                                    WindowBounds(r.left, r.top, r.right, r.bottom)
                                }.getOrNull(),
                            ),
                        )
                    }
                }
            } finally {
                runCatching { window.recycle() }
            }
        }
        val snapshot = WindowSnapshot(active, visible)
        snapshotAtMs = SystemClock.uptimeMillis()
        return snapshotForTest?.invoke(snapshot) ?: snapshot
    }

    /**
     * Issue #132: starts `LocationService` only when [LocationStartPolicy] says the app may hold a
     * location foreground service. The accessibility service runs in the background even while the
     * screen is on, so fine/coarse alone (a while-in-use grant) is not enough on Android 10+:
     * requesting the FGS anyway is the #128 failure in a different call site. A refusal is logged
     * with its reason and retried on the next 60 s tick — revocation or a re-grant changes the
     * answer without a restart.
     */
    private fun ensureLocationServiceRunning() {
        val now = System.currentTimeMillis()
        if (now - lastLocationCheckMs < 60_000L) return
        lastLocationCheckMs = now

        val decision = locationStartDecision(
            isServiceRunning = LocationService.isServiceRunning,
            paired = settings.mayCollectSync(
                consentCurrent = !consentState.isPaused(),
                scopeStillCurrent = !settings.unlinkPendingSync(),
            ),
            hasFineLocation = granted(Manifest.permission.ACCESS_FINE_LOCATION),
            hasCoarseLocation = granted(Manifest.permission.ACCESS_COARSE_LOCATION),
            hasBackgroundLocation = granted(Manifest.permission.ACCESS_BACKGROUND_LOCATION),
            apiLevel = Build.VERSION.SDK_INT,
        ) ?: return
        if (decision != LocationStartPolicy.Decision.START) {
            if (loggedStartDecision != decision) {
                loggedStartDecision = decision
                Log.i(
                    TAG,
                    "not starting LocationService: ${decision.reason} — the app needs fine or coarse location " +
                        "and, on Android 10+, \"Location (allow all the time)\" (#132)",
                )
            }
            return
        }
        loggedStartDecision = null
        runCatching {
            ContextCompat.startForegroundService(this, Intent(this, LocationService::class.java))
        }.onFailure { Log.w(TAG, "the OS refused to start LocationService", it) }
    }

    private fun granted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED

    /**
     * #734 (Flip4, 13 Nov): while [Ringer.isRinging], bring the ring screen back in front of whatever the
     * child opened. Home cannot be swallowed by an activity, and #731 put the screen in its own hidden task,
     * so without this the alarm rings with no way to stop it on the phone.
     *
     * The decision is [RingReentryPolicy]'s — not our own window, debounced, and never when the clock has
     * gone backwards. Only a window change is considered: a content change inside an app is not a screen.
     */
    private fun restoreRingScreen(event: AccessibilityEvent, foreground: String?) {
        if (event.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        // Claude's V1 on #802: the monotonic clock, as #792 uses — a wall-clock change must not delay the
        // screen coming back.
        val now = SystemClock.elapsedRealtime()
        val classOfForeground = foreground?.let { lastClassByPkg[it] }
        when (RingReentryPolicy.decide(
            isRinging = Ringer.isRinging,
            foreground = foreground,
            foregroundClass = classOfForeground,
            ownPackage = packageName,
            nowElapsedMs = now,
            lastRestoreElapsedMs = lastRingRestoreMs,
        )) {
            RingReentryPolicy.Reentry.RESTORE -> {
                lastRingRestoreMs = now
                raiseRingScreen()
            }
            // Claude's V2 on #802: declined only because of the debounce is not "nothing to do" — the child
            // pressed Home a moment after the last launch, and without this the launcher stays in front until
            // something else opens.
            RingReentryPolicy.Reentry.DEFER -> scheduleRingRecheck()
            RingReentryPolicy.Reentry.IGNORE -> Unit
        }
    }

    /** Brings the ring screen to the front, in the task #731 gave it. */
    private fun raiseRingScreen() {
        runCatching {
            startActivity(
                Intent(this, RingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT),
            )
        }.onFailure { Log.w(TAG, "could not bring the ring screen back (#734)", it) }
    }

    private fun scheduleShadeRecheck(delayMs: Long, slot: ShadePulse) {
        if (shadePulse(slot) != null) return
        val task = Runnable {
            setShadePulse(slot, null)
            if (!ShadePolicy.shouldRecheck(isEffectiveLockActive(), calls.isRinging())) return@Runnable
            val dismissed = performGlobalAction(GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE)
            val e06Gen = if (BuildConfig.DEBUG) e06TraceBuffer.currentGeneration() else 0L
            if (e06Gen != 0L) {
                recordE06DismissPostCall(
                    generation = e06Gen,
                    slot = slot.toE06TraceSlot(),
                    locked = isEffectiveLockActive(),
                    ringing = calls.isRinging(),
                    dismissed = dismissed,
                )
            }
            noteShade("pulse $slot")
            if (slot == ShadePulse.FINAL) scheduleShadeFollowUp()
        }
        setShadePulse(slot, task)
        ringRecheckHandler.postDelayed(task, delayMs)
    }

    /**
     * #741 AL01 follow-up (1 failure in 5 emulator samples after the TAIL/FINAL pulses): on a slow device
     * SystemUI can finish expanding the shade after the 2 s FINAL pulse, and no further event arrives, so
     * NotificationShade kept focus over Lock for the test's whole 8 s. After FINAL, dismiss again every
     * [SHADE_FOLLOWUP_MS] only while a SystemUI window still holds focus, at most
     * [ShadePolicy.MAX_SHADE_FOLLOWUPS] times per shade episode ([ShadePolicy.shouldFollowUp]).
     */
    private fun scheduleShadeFollowUp() {
        if (shadeFollowUp != null) return
        val task = Runnable {
            shadeFollowUp = null
            val systemUiFocused = isSystemUiFocused()
            val lockUnfocused = LockActivity.isShowing && lockFocus.lockUnfocused
            val locked = isEffectiveLockActive()
            val ringing = calls.isRinging()
            val go = ShadePolicy.shouldFollowUp(
                locked = locked,
                callRinging = ringing,
                shadeFocused = systemUiFocused || lockUnfocused,
                followUpsDone = shadeFollowUps,
                homeFallbacksDone = shadeHomeFallbacks,
            )
            noteShade(
                "followUp#${shadeFollowUps + 1} go=$go locked=$locked ringing=$ringing " +
                    "systemUiFocused=$systemUiFocused lockUnfocused=$lockUnfocused",
            )
            if (!go) return@Runnable
            if (shadeFollowUps == 0) shadeResyncs = 0 // a new shade episode
            if (shadeFollowUps == 0) shadeHomeFallbacks = 0
            if (shadeFollowUps == 0) shadeDialogHomeCloses = 0
            shadeFollowUps += 1
            val dismissed = performGlobalAction(GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE)
            val e06FollowUpGen = if (BuildConfig.DEBUG) e06TraceBuffer.currentGeneration() else 0L
            if (e06FollowUpGen != 0L) {
                recordE06DismissPostCall(
                    generation = e06FollowUpGen,
                    slot = E06ShadeDiagnostics.TraceSlot.FOLLOWUP,
                    locked = locked,
                    ringing = ringing,
                    dismissed = dismissed,
                )
            }
            // A missing service or failed read counts as locked (no re-sync); no read here can stop the follow-up chain.
            val keyguardLocked = shadeKeyguardLocked()
            // Fresh read confirming BOTH SystemUI TYPE_SYSTEM identity AND the reviewed notification panel marker
            // (osra-security#161: never expand panel or send Home when the focused window is not the shade).
            val (focusedShadeRaw, hasPanelMarkerRaw) = readFocusedShadePanelMarker()
            val focusedShadeWindow = focusedShadeRaw == true
            val hasPanelMarker = hasPanelMarkerRaw == true
            val audioModeNormal = shadeAudioModeNormal()
            val inCall = ShadePolicy.callBlocksShadeResync(audioModeNormal = audioModeNormal, ringing = ringing)
            val resync = ShadePolicy.shouldResyncShade(
                followUpsDone = shadeFollowUps,
                dismissed = dismissed,
                focusedShadeWindow = focusedShadeWindow,
                lockShowing = LockActivity.isShowing,
                keyguardLocked = keyguardLocked,
                resyncsDone = shadeResyncs,
                sosShowing = SosActivity.isOpenOrOpening,
                inCall = inCall,
                pinGateShowing = GuardGateState.showing,
                alarmRinging = Ringer.isRinging,
                homeFallbacksDone = shadeHomeFallbacks,
                hasPanelMarker = hasPanelMarker,
            )
            noteShade(
                "dismissed=$dismissed keyguardLocked=$keyguardLocked focusedShadeWindow=$focusedShadeWindow " +
                    "hasPanelMarker=$hasPanelMarker audioModeNormal=$audioModeNormal " +
                    "inCall=$inCall resync=$resync",
            )
            if (focusedShadeWindow && !hasPanelMarker) {
                handleSystemDialogOverLock()
            }
            if (resync) {
                shadeResyncs += 1
                if (BuildConfig.DEBUG) e06ResyncExpandCount += 1
                val expanded = performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
                val e06ExpandGen = if (BuildConfig.DEBUG) e06TraceBuffer.currentGeneration() else 0L
                if (e06ExpandGen != 0L) {
                    recordE06ExpandPostCall(generation = e06ExpandGen, locked = locked, ringing = ringing, expanded = expanded)
                }
                noteShade("resync expand=$expanded")
                shadeResyncDismiss?.let { ringRecheckHandler.removeCallbacks(it) }
                shadeResyncDismiss = null
                if (expanded) {
                    val dismissAfter = Runnable {
                        shadeResyncDismiss = null
                        // Fresh state at run time: any veto that became active since the expand stops the dismissal.
                        val nowRinging = calls.isRinging()
                        val go2 = ShadePolicy.shouldDismissAfterResync(
                            expandAccepted = true,
                            locked = isEffectiveLockActive(),
                            keyguardLocked = shadeKeyguardLocked(),
                            sosShowing = SosActivity.isOpenOrOpening,
                            inCall = ShadePolicy.callBlocksShadeResync(shadeAudioModeNormal(), nowRinging),
                            pinGateShowing = GuardGateState.showing,
                            alarmRinging = Ringer.isRinging,
                        )
                        val again = if (go2) performGlobalAction(GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE) else null
                        val e06ResyncGen = if (again != null && BuildConfig.DEBUG) e06TraceBuffer.currentGeneration() else 0L
                        if (e06ResyncGen != 0L && again != null) {
                            recordE06DismissPostCall(
                                generation = e06ResyncGen,
                                slot = E06ShadeDiagnostics.TraceSlot.RESYNC_DISMISS,
                                locked = isEffectiveLockActive(),
                                ringing = nowRinging,
                                dismissed = again,
                            )
                        }
                        noteShade("resync dismiss=$again go=$go2 ${shadeWindowFacts()}")
                        // #741 E06 on main 7fedb137: SystemUI accepted the expand yet still refused the dismissal, so the
                        // accessibility action is not registered at all. osra-security#161: no global BACK. Instead, a
                        // node-scoped collapse on the panel container inside SystemUI's own focused window, found and
                        // checked in one fresh read ([collapseShadePanelNode]).
                        val collapse = ShadePolicy.shouldCollapseShadeNode(
                            dismissRefused = again == false,
                            vetoesClear = go2,
                            lockShowing = LockActivity.isShowing,
                        )
                        val collapseResult = if (collapse) collapseShadePanelNode() else null
                        if (collapseResult != null) noteShade("resync $collapseResult")
                        val panelCollapsed = collapseResult?.startsWith("collapse=true") == true
                        if (again == false) tryShadeHomeFallback(dismissRefused = true, panelCollapsed = panelCollapsed)
                    }
                    shadeResyncDismiss = dismissAfter
                    ringRecheckHandler.postDelayed(dismissAfter, ShadePolicy.SHADE_RESYNC_DISMISS_MS)
                }
            }
            if (shadeHomeFallbacks >= ShadePolicy.MAX_SHADE_HOME_FALLBACKS &&
                !systemUiFocused &&
                (!LockActivity.isShowing || lockUnfocused) &&
                ShadePolicy.shouldRaiseLockAfterShadeHome(
                    locked = locked,
                    keyguardLocked = keyguardLocked,
                    sosShowing = emergencyScreenOpen(),
                    inCall = inCall,
                    pinGateShowing = GuardGateState.showing,
                    alarmRinging = Ringer.isRinging,
                )
            ) {
                raiseLockForShadeHome(slot = E06ShadeDiagnostics.TraceSlot.POST_HOME_RECHECK_RAISE)
            }
            scheduleShadeFollowUp()
        }
        shadeFollowUp = task
        ringRecheckHandler.postDelayed(task, ShadePolicy.followUpDelayMs(shadeFollowUps))
    }

    /** #741 AL01 E06 / osra-security#163: keyguard state for the shade re-sync; missing or failed reads are "locked". */
    private fun shadeKeyguardLocked(): Boolean = ShadePolicy.keyguardLockedOrUnknown(
        runCatching { getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked }.getOrNull(),
    )

    /**
     * #741 AL01 E06 / osra-security#161: one fresh read of the focused window. Only when it is SystemUI's system-type
     * window, search breadth-first for the node whose view id is a reviewed panel marker
     * ([ShadePolicy.PANEL_MARKER_IDS]); an unknown marker skips the action. The collapse runs on that node alone, and
     * only if it offers ACTION_COLLAPSE and covers at least [ShadePolicy.MIN_COLLAPSE_AREA_PCT] of the window. Every
     * acquired handle (root, visited and queued) counts against [ShadePolicy.MAX_COLLAPSE_SCAN_NODES] and is recycled
     * in one `finally`. Returns a numeric/boolean trace entry only.
     */
    private fun collapseShadePanelNode(): String {
        val e06PanelGen = if (BuildConfig.DEBUG) e06TraceBuffer.currentGeneration() else 0L
        val focused = runCatching { windows.firstOrNull { it.isFocused } }.getOrNull()
        if (focused == null) {
            if (e06PanelGen != 0L) {
                recordE06PanelResult(generation = e06PanelGen, result = E06ShadeDiagnostics.PanelCheckResult.NO_WINDOW)
            }
            return "collapse=noWindow"
        }
        val acquired = ArrayList<AccessibilityNodeInfo>()
        try {
            val root = runCatching { focused.root }.getOrNull()
            if (root == null) {
                if (e06PanelGen != 0L) {
                    recordE06PanelResult(generation = e06PanelGen, result = E06ShadeDiagnostics.PanelCheckResult.NO_ROOT)
                }
                return "collapse=noRoot"
            }
            acquired.add(root)
            val isShade = runCatching {
                ShadePolicy.isFocusedShadeWindow(
                    focused.type == AccessibilityWindowInfo.TYPE_SYSTEM,
                    root.packageName?.toString(),
                )
            }.getOrDefault(false)
            if (!isShade && e06PanelGen != 0L) {
                recordE06PanelResult(generation = e06PanelGen, result = E06ShadeDiagnostics.PanelCheckResult.NOT_SHADE, scanned = acquired.size)
            }
            if (!isShade) return "collapse=notShade"
            val window = android.graphics.Rect().also { focused.getBoundsInScreen(it) }
            val windowArea = (window.width().toLong() * window.height()).coerceAtLeast(1L)
            val queue = ArrayDeque<AccessibilityNodeInfo>().apply { add(root) }
            var panel: AccessibilityNodeInfo? = null
            while (queue.isNotEmpty() && panel == null) {
                val node = queue.removeFirst()
                val id = runCatching { node.viewIdResourceName }.getOrNull()
                if (ShadePolicy.isPanelMarker(id)) {
                    panel = node
                    break
                }
                val kids = runCatching { node.childCount }.getOrDefault(0)
                for (i in 0 until kids) {
                    if (acquired.size >= ShadePolicy.MAX_COLLAPSE_SCAN_NODES) break
                    runCatching { node.getChild(i) }.getOrNull()?.let {
                        acquired.add(it)
                        queue.add(it)
                    }
                }
            }
            if (panel == null && e06PanelGen != 0L) {
                recordE06PanelResult(generation = e06PanelGen, result = E06ShadeDiagnostics.PanelCheckResult.NO_MARKER, scanned = acquired.size)
            }
            val target = panel ?: return "collapse=noMarker scanned=${acquired.size}"
            val offers = runCatching {
                target.actionList.any { it.id == AccessibilityNodeInfo.AccessibilityAction.ACTION_COLLAPSE.id }
            }.getOrDefault(false)
            val box = android.graphics.Rect().also { runCatching { target.getBoundsInScreen(it) } }
            val areaPct = (box.width().toLong() * box.height() * 100 / windowArea).toInt()
            val pkg = runCatching { target.packageName?.toString() }.getOrNull()
            if (!ShadePolicy.isPanelCollapseTarget(true, offers, areaPct, pkg)) {
                // #741 E06 on main 556ad72d: the marked panel offered no collapse. Record the platform action ids it
                // does offer (integers only) so the next step can be chosen from evidence.
                val ids = ShadePolicy.actionIdsForTrace(runCatching { target.actionList.map { it.id } }.getOrNull())
                if (e06PanelGen != 0L) {
                    recordE06PanelResult(
                        generation = e06PanelGen,
                        result = E06ShadeDiagnostics.PanelCheckResult.NOT_TARGET,
                        offers = offers,
                        areaPct = areaPct,
                        scanned = acquired.size,
                        actionIds = runCatching { target.actionList.map { it.id } }.getOrNull().orEmpty(),
                    )
                }
                return "collapse=notTarget offers=$offers areaPct=$areaPct ids=$ids scanned=${acquired.size}"
            }
            val done = runCatching {
                target.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_COLLAPSE.id)
            }.getOrDefault(false)
            if (e06PanelGen != 0L) {
                recordE06PanelResult(
                    generation = e06PanelGen,
                    result = if (done) E06ShadeDiagnostics.PanelCheckResult.COLLAPSED else E06ShadeDiagnostics.PanelCheckResult.REFUSED,
                    offers = offers,
                    areaPct = areaPct,
                    scanned = acquired.size,
                )
            }
            return "collapse=$done scanned=${acquired.size}"
        } finally {
            acquired.forEach { runCatching { it.recycle() } }
        }
    }

    /**
     * #741 AL01 E06 / osra-security#161: API 34 build-time-gated Home fallback when platform
     * dismissal is refused because action 15 is absent from [systemActions]. Reads the focused
     * SystemUI window + [ShadePolicy.PANEL_MARKER_IDS], [systemActions], and every veto fresh
     * immediately before pressing Home; any unreadable read or active veto skips Home.
     */
    private fun tryShadeHomeFallback(dismissRefused: Boolean, panelCollapsed: Boolean) {
        val homeSent = ShadePolicy.executeShadeHomeFallback(
            buildSwitchEnabled = BuildConfig.SHADE_HOME_FALLBACK_ENABLED && BuildConfig.DEBUG,
            apiLevel = Build.VERSION.SDK_INT,
            dismissRefused = dismissRefused,
            panelCollapsed = panelCollapsed,
            homeFallbacksDone = shadeHomeFallbacks,
            readFocusedShadeAndMarker = { readFocusedShadePanelMarker() },
            readHasDismissAction15 = { readHasDismissAction15() },
            readLocked = { isEffectiveLockActive() },
            readLockShowing = { LockActivity.isShowing },
            readKeyguardLocked = { shadeKeyguardLocked() },
            readSosShowing = { emergencyScreenOpen() },
            readInCall = { ShadePolicy.callBlocksShadeResync(shadeAudioModeNormal(), calls.isRinging()) },
            readPinGateShowing = { GuardGateState.showing },
            readAlarmRinging = { Ringer.isRinging },
            onBeforePerformHome = {
                shadeHomeFallbacks += 1
                if (BuildConfig.DEBUG) {
                    e06HomeFallbackCount += 1
                    if (e06TraceBuffer.isEnabled()) {
                        e06HomeSentAtElapsedMs = SystemClock.elapsedRealtime()
                    }
                }
            },
            performHome = { performGlobalAction(GLOBAL_ACTION_HOME) },
        ) ?: return
        // Dispatch the immediate post-Home Lock raise BEFORE debug post-call IPC tracing so
        // trace reads never delay LockActivity by 150-260 ms.
        if (homeSent) onShadeHomeFallbackDispatched()
        val e06HomeGen = if (BuildConfig.DEBUG) e06TraceBuffer.currentGeneration() else 0L
        if (e06HomeGen != 0L) {
            recordE06HomeFallbackPostCall(
                generation = e06HomeGen,
                locked = isEffectiveLockActive(),
                ringing = calls.isRinging(),
                homeReturned = homeSent,
            )
        }
        noteShade("resync home=$homeSent")
    }

    /**
     * #741 AL01 E06 / osra-security#161: one fresh read of the focused window confirming both
     * SystemUI `TYPE_SYSTEM` identity and a reviewed [ShadePolicy.PANEL_MARKER_IDS] node.
     * Unreadable facts return `null` (fail closed); every acquired handle is recycled in `finally`.
     */
    private fun readFocusedShadePanelMarker(): Pair<Boolean?, Boolean?> {
        val focused = runCatching { windows.firstOrNull { it.isFocused } }.getOrNull() ?: return null to null
        val acquired = ArrayList<AccessibilityNodeInfo>()
        try {
            val root = runCatching { focused.root }.getOrNull() ?: return null to null
            acquired.add(root)
            val isSystemType = runCatching { focused.type == AccessibilityWindowInfo.TYPE_SYSTEM }.getOrNull()
            val rootPkg = runCatching { root.packageName?.toString() }.getOrNull()
            if (isSystemType == null || rootPkg == null) return null to null
            val isShade = ShadePolicy.isFocusedShadeWindow(isSystemType, rootPkg)
            if (!isShade) return false to false
            val queue = ArrayDeque<AccessibilityNodeInfo>().apply { add(root) }
            while (queue.isNotEmpty()) {
                val node = queue.removeFirst()
                val id = runCatching { node.viewIdResourceName }.getOrNull()
                if (ShadePolicy.isPanelMarker(id)) return true to true
                val kids = runCatching { node.childCount }.getOrDefault(0)
                for (i in 0 until kids) {
                    if (acquired.size >= ShadePolicy.MAX_COLLAPSE_SCAN_NODES) break
                    runCatching { node.getChild(i) }.getOrNull()?.let {
                        acquired.add(it)
                        queue.add(it)
                    }
                }
            }
            return true to false
        } finally {
            acquired.forEach { runCatching { it.recycle() } }
        }
    }

    private fun readHasDismissAction15(): Boolean? = postCallHasDismissAction15()

    /**
     * #741 E06 diagnostics, numbers only: the focused window's height as a percentage of the display, and its root's
     * child count. A collapsed shade that still holds focus shows a small height or no children.
     */
    private fun shadeWindowFacts(): String = runCatching {
        val focused = windows.firstOrNull { it.isFocused } ?: return@runCatching "facts=none"
        val bounds = android.graphics.Rect().also { focused.getBoundsInScreen(it) }
        val screen = resources.displayMetrics.heightPixels.coerceAtLeast(1)
        val root = focused.root
        val kids = try {
            root?.childCount ?: -1
        } finally {
            runCatching { root?.recycle() }
        }
        "heightPct=${bounds.height() * 100 / screen} kids=$kids"
    }.getOrDefault("facts=unreadable")

    /** osra-security#160: true for the normal audio mode, false for any call or ringtone mode, null when unreadable. */
    private fun shadeAudioModeNormal(): Boolean? = runCatching {
        getSystemService(android.media.AudioManager::class.java)?.mode
    }.getOrNull()?.let { it == android.media.AudioManager.MODE_NORMAL }

    /**
     * #741 AL01 E06 (failed again at the folded head, with focus on NotificationShade for the test's
     * whole 8 s): LockActivity losing window focus while Lock is on is the one signal we own, so it no
     * longer depends on SystemUI sending a window event or on the accessibility window list marking the
     * shade focused. It starts the same bounded, state-checked follow-up chain; it never dismisses at
     * once, so the gesture that opened the shade is not fought mid-animation.
     */
    private fun startShadeFollowUpOnLockFocusLoss() {
        val locked = LockState.isActive(this) || isEffectiveLockActive()
        val e06Gen = if (BuildConfig.DEBUG) e06TraceBuffer.currentGeneration() else 0L
        if (e06Gen != 0L) {
            recordE06FocusLoss(generation = e06Gen, locked = locked, ringing = calls.isRinging())
        }
        noteShade("lockFocusLost locked=$locked ringing=${calls.isRinging()}")
        if (!ShadePolicy.shouldRecheck(locked, calls.isRinging())) return
        if (shadeFollowUp == null) shadeFollowUps = 0
        scheduleShadeFollowUp()
    }

    /**
     * #741 AL01 / osra-security#161: once LockActivity regains input focus AND no shade panel
     * window is present, the current shade episode is over — cancel any pending follow-up and
     * reset the episode counters so a subsequent shade pull gets a fresh budget. A momentary
     * focus return while a panel is still visible or unreadable fails closed without resetting.
     */
    private fun resetShadeEpisodeOnLockFocusGained() {
        val lockHasFocus = LockActivity.isShowing && !lockFocus.lockUnfocused
        val panelPresent = isAnyShadePanelWindowPresent()
        if (!ShadePolicy.shouldResetShadeEpisode(lockHasFocus = lockHasFocus, panelWindowPresent = panelPresent)) {
            return
        }
        shadeFollowUp?.let { ringRecheckHandler.removeCallbacks(it) }
        shadeFollowUp = null
        shadeResyncDismiss?.let { ringRecheckHandler.removeCallbacks(it) }
        shadeResyncDismiss = null
        shadeDialogCheck?.let { ringRecheckHandler.removeCallbacks(it) }
        shadeDialogCheck = null
        shadeFollowUps = 0
        shadeResyncs = 0
        shadeHomeFallbacks = 0
        shadeDialogHomeCloses = 0
    }

    /**
     * #741 AL01 / osra-security#161: fail-closed check across visible accessibility windows for
     * any SystemUI `TYPE_SYSTEM` window carrying a reviewed [ShadePolicy.PANEL_MARKER_IDS] node.
     * Returns `null` if the window list cannot be read, `true` if a panel marker is seen, and
     * `false` only when the window list was read cleanly and no panel marker is present.
     */
    private fun isAnyShadePanelWindowPresent(): Boolean? {
        if (isSystemUiFocused()) return true
        val currentWindows = runCatching { windows }.getOrNull()?.takeIf { it.isNotEmpty() } ?: return null
        val acquired = ArrayList<AccessibilityNodeInfo>()
        try {
            for (win in currentWindows) {
                val isSystemType = runCatching { win.type == AccessibilityWindowInfo.TYPE_SYSTEM }.getOrNull() ?: return null
                if (!isSystemType) continue
                val root = runCatching { win.root }.getOrNull() ?: continue
                acquired.add(root)
                val rootPkg = runCatching { root.packageName?.toString() }.getOrNull()
                if (!ShadePolicy.isFocusedShadeWindow(true, rootPkg)) continue
                val queue = ArrayDeque<AccessibilityNodeInfo>().apply { add(root) }
                var scannedForWindow = 1
                while (queue.isNotEmpty()) {
                    val node = queue.removeFirst()
                    val id = runCatching { node.viewIdResourceName }.getOrNull()
                    if (ShadePolicy.isPanelMarker(id)) return true
                    val kids = runCatching { node.childCount }.getOrDefault(0)
                    for (i in 0 until kids) {
                        if (scannedForWindow >= ShadePolicy.MAX_COLLAPSE_SCAN_NODES) break
                        runCatching { node.getChild(i) }.getOrNull()?.let {
                            acquired.add(it)
                            queue.add(it)
                            scannedForWindow += 1
                        }
                    }
                }
            }
            return false
        } finally {
            acquired.forEach { runCatching { it.recycle() } }
        }
    }

    private fun noteShade(entry: String) {
        shadeTrace.addLast("${android.os.SystemClock.uptimeMillis() % 100_000} $entry")
        while (shadeTrace.size > SHADE_TRACE_MAX) shadeTrace.removeFirst()
        shadeTraceSnapshot = shadeTrace.joinToString(" | ")
    }

    /**
     * #741 AO02 / osra-security#161: schedule a single coalesced check when a non-excluded
     * SystemUI window takes focus over Lock so connectivity (`InternetDialog`) and unrecognized
     * system dialogs close promptly without expanding the notification panel.
     */
    private fun scheduleSystemDialogCheck() {
        shadeDialogCheck?.let { ringRecheckHandler.removeCallbacks(it) }
        val task = Runnable {
            shadeDialogCheck = null
            handleSystemDialogOverLock()
        }
        shadeDialogCheck = task
        ringRecheckHandler.postDelayed(task, SystemDialogPolicy.DIALOG_CHECK_DELAY_MS)
    }

    /**
     * #741 AO02 / osra-security#161: language-independent low-battery / Battery Saver check used
     * by [SystemDialogPolicy.isBatteryDialog] so battery dialogs are recognized in Arabic and every
     * other locale without relying on English title strings.
     */
    private fun isBatteryLowOrPowerSave(): Boolean {
        val powerSave = runCatching {
            (getSystemService(android.content.Context.POWER_SERVICE) as? android.os.PowerManager)?.isPowerSaveMode == true
        }.getOrDefault(false)
        if (powerSave) return true
        return runCatching {
            val bm = getSystemService(android.content.Context.BATTERY_SERVICE) as? android.os.BatteryManager
                ?: return@runCatching false
            val level = bm.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY)
            val charging = bm.isCharging
            level in 0..SystemDialogPolicy.LOW_BATTERY_THRESHOLD_PCT && !charging
        }.getOrDefault(false)
    }

    /**
     * #741 AO02 / osra-security#161: inspect the currently focused SystemUI window fresh (all
     * acquired nodes recycled in `finally`) and execute [SystemDialogPolicy.decide]:
     * - truncated or unreadable scans produce [SystemDialogPolicy.PanelScanState.UNKNOWN] and do nothing,
     * - missing window class or in-window power menu markers do nothing,
     * - recognized battery dialogs (language-independent) wait without Home (`WAIT_BATTERY_DIALOG`),
     * - dialogs with a reviewed close button dismiss without Home (`CLICK_SAFE_DISMISS`),
     * - unrecognized SystemUI dialogs close once via bounded Home + post-Home Lock raise
     *   (`CLOSE_VIA_HOME`) when enabled and every veto is clear.
     */
    private fun handleSystemDialogOverLock() {
        val focused = runCatching { windows.firstOrNull { it.isFocused } }.getOrNull() ?: return
        val acquired = ArrayList<AccessibilityNodeInfo>()
        try {
            val root = runCatching { focused.root }.getOrNull() ?: return
            acquired.add(root)
            val isSystemType = runCatching { focused.type == AccessibilityWindowInfo.TYPE_SYSTEM }.getOrNull()
            val focusedPkg = runCatching { root.packageName?.toString() }.getOrNull()
            val windowClass = lastClassByPkg[ShadePolicy.SHADE_PACKAGE]
            val scan = SystemDialogPolicy.scanTree(
                root = root,
                readClassName = { it.className?.toString() },
                readViewId = { it.viewIdResourceName },
                isClickableAndEnabled = { it.isClickable && it.isEnabled },
                readChildCount = { it.childCount },
                readChild = { node, index -> node.getChild(index) },
                onAcquire = { acquired.add(it) },
            )
            val panelScan = scan.panelScan
            val viewIds = scan.viewIds
            val nodeClassNames = scan.nodeClassNames
            val safeDismissNode = scan.safeDismissNode
            val locked = isEffectiveLockActive()
            val keyguardLocked = shadeKeyguardLocked()
            val inCall = ShadePolicy.callBlocksShadeResync(shadeAudioModeNormal(), calls.isRinging())
            val buildEnabled = BuildConfig.SHADE_HOME_FALLBACK_ENABLED && BuildConfig.DEBUG
            val batteryLowOrPowerSave = isBatteryLowOrPowerSave()
            val action = SystemDialogPolicy.decide(
                SystemDialogPolicy.Snapshot(
                    focusedPackage = focusedPkg,
                    focusedIsSystemType = isSystemType,
                    focusedWindowClass = windowClass,
                    panelScan = panelScan,
                    safeDismissButtonPresent = safeDismissNode != null,
                    viewIds = viewIds,
                    nodeClassNames = nodeClassNames,
                    batteryLowOrPowerSave = batteryLowOrPowerSave,
                    locked = locked,
                    lockShowing = LockActivity.isShowing,
                    keyguardLocked = keyguardLocked,
                    sosShowing = emergencyScreenOpen(),
                    inCall = inCall,
                    pinGateShowing = GuardGateState.showing,
                    alarmRinging = Ringer.isRinging,
                    homeFallbackBuildEnabled = buildEnabled,
                    dialogHomeClosesDone = shadeDialogHomeCloses,
                ),
            )
            when (action) {
                SystemDialogPolicy.Action.NONE -> {
                    if (focusedPkg == ShadePolicy.SHADE_PACKAGE) {
                        noteShade("sysDialog=none panelScan=$panelScan cls=${windowClass ?: "null"}")
                    }
                }
                SystemDialogPolicy.Action.WAIT_BATTERY_DIALOG -> {
                    noteShade("sysDialog=waitBattery lowOrSaver=$batteryLowOrPowerSave")
                }
                SystemDialogPolicy.Action.CLICK_SAFE_DISMISS -> {
                    val clicked = runCatching {
                        safeDismissNode?.performAction(AccessibilityNodeInfo.ACTION_CLICK) == true
                    }.getOrDefault(false)
                    noteShade("sysDialog=safeDismiss clicked=$clicked")
                    if (!clicked && !windowClass.isNullOrBlank() && buildEnabled &&
                        shadeDialogHomeCloses < SystemDialogPolicy.MAX_DIALOG_HOME_CLOSES
                    ) {
                        shadeDialogHomeCloses += 1
                        if (BuildConfig.DEBUG) e06HomeFallbackCount += 1
                        val sent = performGlobalAction(GLOBAL_ACTION_HOME)
                        if (sent) onShadeHomeFallbackDispatched()
                        noteShade("sysDialog=homeAfterClickFail sent=$sent")
                    }
                }
                SystemDialogPolicy.Action.CLOSE_VIA_HOME -> {
                    shadeDialogHomeCloses += 1
                    if (BuildConfig.DEBUG) e06HomeFallbackCount += 1
                    val sent = performGlobalAction(GLOBAL_ACTION_HOME)
                    if (sent) onShadeHomeFallbackDispatched()
                    noteShade("sysDialog=home sent=$sent")
                }
            }
        } finally {
            acquired.forEach { runCatching { it.recycle() } }
        }
    }

    /**
     * #741 AL01 / osra-security#161: schedule the bounded post-Home Lock raise (+120 ms) and two
     * follow-up rechecks (+350 ms, +600 ms) immediately after Home fallback so we beat the
     * launcher without issuing a no-op +5 ms launch before Home leaves SystemUI or thrashing
     * ActivityTaskManager on content-change events. Never cancels later checks on an early OK in
     * case a late-landing Home buries LockActivity (#2017). Every step re-reads all vetoes fresh.
     */
    private fun onShadeHomeFallbackDispatched() {
        cancelPostHomeLockRechecks()
        val initialRaise = Runnable {
            shadePostHomeRecheck1 = null
            val locked = isEffectiveLockActive()
            val keyguardLocked = shadeKeyguardLocked()
            val inCall = ShadePolicy.callBlocksShadeResync(shadeAudioModeNormal(), calls.isRinging())
            if (ShadePolicy.shouldRaiseLockAfterShadeHome(
                    locked = locked,
                    keyguardLocked = keyguardLocked,
                    sosShowing = emergencyScreenOpen(),
                    inCall = inCall,
                    pinGateShowing = GuardGateState.showing,
                    alarmRinging = Ringer.isRinging,
                )
            ) {
                raiseLockForShadeHome(slot = E06ShadeDiagnostics.TraceSlot.POST_HOME_LOCK_RAISE)
            }
        }
        val check1 = Runnable {
            shadePostHomeRecheck2 = null
            recheckLockAfterShadeHome()
        }
        val check2 = Runnable {
            shadePostHomeRecheck3 = null
            recheckLockAfterShadeHome()
        }
        shadePostHomeRecheck1 = initialRaise
        shadePostHomeRecheck2 = check1
        shadePostHomeRecheck3 = check2
        ringRecheckHandler.postDelayed(initialRaise, ShadePolicy.SHADE_POST_HOME_RAISE_DELAY_MS)
        ringRecheckHandler.postDelayed(check1, ShadePolicy.SHADE_POST_HOME_RECHECK_1_MS)
        ringRecheckHandler.postDelayed(check2, ShadePolicy.SHADE_POST_HOME_RECHECK_2_MS)
    }

    private fun recheckLockAfterShadeHome() {
        val locked = isEffectiveLockActive()
        val ringing = calls.isRinging()
        val lockHasFocus = LockActivity.isShowing && !lockFocus.lockUnfocused
        val shadeFocused = isSystemUiFocused()
        val shouldRaise = ShadePolicy.shouldRecheckRaiseLockAfterShadeHome(
            lockHasFocus = lockHasFocus,
            shadeFocused = shadeFocused,
            locked = locked,
            keyguardLocked = shadeKeyguardLocked(),
            sosShowing = emergencyScreenOpen(),
            inCall = ShadePolicy.callBlocksShadeResync(shadeAudioModeNormal(), ringing),
            pinGateShowing = GuardGateState.showing,
            alarmRinging = Ringer.isRinging,
        )
        if (shouldRaise) {
            raiseLockForShadeHome(slot = E06ShadeDiagnostics.TraceSlot.POST_HOME_RECHECK_RAISE)
        } else if (lockHasFocus && !shadeFocused) {
            resetShadeEpisodeOnLockFocusGained()
            recordE06PostHomeSlot(
                slot = E06ShadeDiagnostics.TraceSlot.POST_HOME_RECHECK_OK,
                locked = locked,
                ringing = ringing,
            )
            noteShade("resync postHomeRecheck=ok")
        }
    }

    private fun raiseLockForShadeHome(slot: E06ShadeDiagnostics.TraceSlot) {
        val mode = effectiveLockMode()
        if (!LockEnforcementPolicy.isLockingMode(mode)) return
        // Do not stamp lastReraiseMs here: a late-landing GLOBAL_ACTION_HOME can surface the launcher
        // 200-450 ms later, and stamping lastReraiseMs triggers the 700 ms RERAISE_DEBOUNCE_MS in
        // enforceLockState() right when NexusLauncher appears. Clearing it lets enforceLockState()
        // cover the launcher immediately on the first window event.
        lastReraiseMs = 0L
        lockRetryBudget.reset()
        runCatching {
            startActivity(
                Intent(this, com.familyshield.agent.commands.LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                    .putExtra(com.familyshield.agent.commands.LockActivity.EXTRA_MODE, mode),
            )
        }.onFailure { Log.w(TAG, "could not raise LockActivity after shade Home fallback", it) }
        recordE06PostHomeSlot(slot = slot, locked = true, ringing = calls.isRinging())
        noteShade("resync ${slot.name}")
    }

    private fun recordE06PostHomeSlot(slot: E06ShadeDiagnostics.TraceSlot, locked: Boolean, ringing: Boolean) {
        if (!BuildConfig.DEBUG) return
        val gen = e06TraceBuffer.currentGeneration()
        if (gen == 0L) return
        val focusClass = postCallFocusClass()
        e06TraceBuffer.recordIfGenerationMatches(
            expectedGeneration = gen,
            nowElapsedMs = SystemClock.elapsedRealtime(),
            slot = slot,
            locked = locked,
            ringing = ringing,
            postCallFocusClass = focusClass,
        )
    }

    private fun cancelPostHomeLockRechecks() {
        shadePostHomeRecheck1?.let { ringRecheckHandler.removeCallbacks(it) }
        shadePostHomeRecheck1 = null
        shadePostHomeRecheck2?.let { ringRecheckHandler.removeCallbacks(it) }
        shadePostHomeRecheck2 = null
        shadePostHomeRecheck3?.let { ringRecheckHandler.removeCallbacks(it) }
        shadePostHomeRecheck3 = null
    }

    /** True while a SystemUI window (the expanded shade) holds input focus; false if the list is unreadable. */
    private fun isSystemUiFocused(): Boolean =
        runCatching { windows }.getOrNull().orEmpty().any { window ->
            runCatching {
                if (window.type != AccessibilityWindowInfo.TYPE_SYSTEM || !window.isFocused) return@runCatching false
                val root = window.root ?: return@runCatching false
                val pkg = root.packageName?.toString()
                runCatching { root.recycle() }
                pkg == ShadePolicy.SHADE_PACKAGE
            }.getOrDefault(false)
        }

    private fun shadePulse(slot: ShadePulse): Runnable? = when (slot) {
        ShadePulse.STATE -> shadeRecheck
        ShadePulse.LATE -> shadeLateRecheck
        ShadePulse.TAIL -> shadeTailRecheck
        ShadePulse.FINAL -> shadeFinalRecheck
        ShadePulse.CONTENT -> shadeContentRecheck
    }

    private fun setShadePulse(slot: ShadePulse, task: Runnable?) {
        when (slot) {
            ShadePulse.STATE -> shadeRecheck = task
            ShadePulse.LATE -> shadeLateRecheck = task
            ShadePulse.TAIL -> shadeTailRecheck = task
            ShadePulse.FINAL -> shadeFinalRecheck = task
            ShadePulse.CONTENT -> shadeContentRecheck = task
        }
    }

    private fun ShadePulse.toE06TraceSlot(): E06ShadeDiagnostics.TraceSlot = when (this) {
        ShadePulse.STATE -> E06ShadeDiagnostics.TraceSlot.PULSE_STATE
        ShadePulse.CONTENT -> E06ShadeDiagnostics.TraceSlot.PULSE_CONTENT
        ShadePulse.LATE -> E06ShadeDiagnostics.TraceSlot.PULSE_LATE
        ShadePulse.TAIL -> E06ShadeDiagnostics.TraceSlot.PULSE_TAIL
        ShadePulse.FINAL -> E06ShadeDiagnostics.TraceSlot.PULSE_FINAL
    }

    private fun postCallHasDismissAction15(): Boolean? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            runCatching {
                systemActions.any { it.id == GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE }
            }.getOrNull()
        } else {
            null
        }

    private fun postCallFocusClass(): E06ShadeDiagnostics.FocusClass {
        val focused = runCatching { windows.firstOrNull { it.isFocused } }.getOrNull()
            ?: return E06ShadeDiagnostics.FocusClass.NONE
        val isSystem = runCatching { focused.type == AccessibilityWindowInfo.TYPE_SYSTEM }.getOrNull()
        val root = runCatching { focused.root }.getOrNull()
        val rootPkg = try {
            runCatching { root?.packageName?.toString() }.getOrNull()
        } finally {
            runCatching { root?.recycle() }
        }
        return E06ShadeDiagnostics.classifyFocusClass(
            windowPresent = true,
            isSystemWindow = isSystem,
            rootPackage = rootPkg,
            ownPackage = packageName,
        )
    }

    private fun recordE06FocusLoss(generation: Long, locked: Boolean, ringing: Boolean) {
        if (!BuildConfig.DEBUG || generation == 0L) return
        val focusClass = postCallFocusClass()
        e06TraceBuffer.recordIfGenerationMatches(
            expectedGeneration = generation,
            nowElapsedMs = SystemClock.elapsedRealtime(),
            slot = E06ShadeDiagnostics.TraceSlot.LOCK_FOCUS_LOST,
            locked = locked,
            ringing = ringing,
            postCallFocusClass = focusClass,
        )
    }

    private fun recordE06DismissPostCall(
        generation: Long,
        slot: E06ShadeDiagnostics.TraceSlot,
        locked: Boolean,
        ringing: Boolean,
        dismissed: Boolean,
    ) {
        if (!BuildConfig.DEBUG || generation == 0L) return
        val hasAction15 = postCallHasDismissAction15()
        val focusClass = postCallFocusClass()
        e06TraceBuffer.recordIfGenerationMatches(
            expectedGeneration = generation,
            nowElapsedMs = SystemClock.elapsedRealtime(),
            slot = slot,
            locked = locked,
            ringing = ringing,
            dismissReturned = dismissed,
            postCallHasDismissAction15 = hasAction15,
            postCallFocusClass = focusClass,
        )
    }

    private fun recordE06ExpandPostCall(generation: Long, locked: Boolean, ringing: Boolean, expanded: Boolean) {
        if (!BuildConfig.DEBUG || generation == 0L) return
        val focusClass = postCallFocusClass()
        e06TraceBuffer.recordIfGenerationMatches(
            expectedGeneration = generation,
            nowElapsedMs = SystemClock.elapsedRealtime(),
            slot = E06ShadeDiagnostics.TraceSlot.RESYNC_EXPAND,
            locked = locked,
            ringing = ringing,
            expandReturned = expanded,
            postCallFocusClass = focusClass,
        )
    }

    private fun recordE06PanelResult(
        generation: Long,
        result: E06ShadeDiagnostics.PanelCheckResult,
        offers: Boolean? = null,
        areaPct: Int? = null,
        scanned: Int? = null,
        actionIds: List<Int> = emptyList(),
    ) {
        if (!BuildConfig.DEBUG || generation == 0L) return
        val focusClass = postCallFocusClass()
        e06TraceBuffer.recordIfGenerationMatches(
            expectedGeneration = generation,
            nowElapsedMs = SystemClock.elapsedRealtime(),
            slot = E06ShadeDiagnostics.TraceSlot.PANEL_COLLAPSE,
            locked = isEffectiveLockActive(),
            ringing = calls.isRinging(),
            postCallFocusClass = focusClass,
            panelResult = result,
            panelOffersCollapse = offers,
            panelAreaPct = areaPct,
            panelScannedNodes = scanned,
            panelActionIds = actionIds,
        )
    }

    private fun recordE06HomeFallbackPostCall(
        generation: Long,
        locked: Boolean,
        ringing: Boolean,
        homeReturned: Boolean,
    ) {
        if (!BuildConfig.DEBUG || generation == 0L) return
        val hasAction15 = postCallHasDismissAction15()
        val focusClass = postCallFocusClass()
        e06TraceBuffer.recordIfGenerationMatches(
            expectedGeneration = generation,
            nowElapsedMs = SystemClock.elapsedRealtime(),
            slot = E06ShadeDiagnostics.TraceSlot.HOME_FALLBACK,
            locked = locked,
            ringing = ringing,
            postCallHasDismissAction15 = hasAction15,
            homeReturned = homeReturned,
            postCallFocusClass = focusClass,
        )
    }

    private fun recordE06LauncherSeen(generation: Long, locked: Boolean, ringing: Boolean) {
        if (!BuildConfig.DEBUG || generation == 0L) return
        val focusClass = postCallFocusClass()
        e06TraceBuffer.recordIfGenerationMatches(
            expectedGeneration = generation,
            nowElapsedMs = SystemClock.elapsedRealtime(),
            slot = E06ShadeDiagnostics.TraceSlot.LAUNCHER_SEEN,
            locked = locked,
            ringing = ringing,
            postCallFocusClass = focusClass,
        )
    }

    /** One delayed re-check at the end of the debounce; it does nothing if the ring has stopped by then. */
    private fun scheduleRingRecheck() {
        if (ringRecheck != null) return
        val task = Runnable {
            ringRecheck = null
            if (!Ringer.isRinging) return@Runnable
            // #802 V4 (Claude): decide again on the window that is in front **now**. The screen it deferred
            // over may have become the PIN gate in the meantime, and raising the ring screen over a parent
            // typing their PIN is the one thing the exemption exists to prevent.
            // Hydrogen's item 2 (#802): the node is a native allocation; recycle it like windowSnapshot() does.
            val inFront = runCatching {
                val root = rootInActiveWindow ?: return@runCatching null
                try {
                    root.packageName?.toString()
                } finally {
                    runCatching { root.recycle() }
                }
            }.getOrNull()
            val clsNow = inFront?.let { lastClassByPkg[it] }
            val now = SystemClock.elapsedRealtime()
            when (RingReentryPolicy.decide(
                isRinging = true,
                foreground = inFront,
                foregroundClass = clsNow,
                ownPackage = packageName,
                nowElapsedMs = now,
                lastRestoreElapsedMs = lastRingRestoreMs,
            )) {
                RingReentryPolicy.Reentry.RESTORE -> {
                    lastRingRestoreMs = now
                    raiseRingScreen()
                }
                RingReentryPolicy.Reentry.DEFER -> scheduleRingRecheck()
                RingReentryPolicy.Reentry.IGNORE -> Unit
            }
        }
        ringRecheck = task
        ringRecheckHandler.postDelayed(task, RingReentryPolicy.DEBOUNCE_MS)
    }

    /**
     * ADR-0010 §3: when the foreground window is the OS screen that would strip protection
     * (deactivate admin / uninstall / app-info for this package), step in front of it with the
     * parent-PIN gate and tell the parent. Cheap by construction: only window-change events from
     * system packages are inspected, texts are read once, and a 1.5-s debounce stops the gate from
     * being launched twice for the same screen.
     */
    private fun guardProtectionScreens(event: AccessibilityEvent, pkg: String?) {
        if (event.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED &&
            event.eventType != AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED
        ) return
        // osra-security#5: the window's class is what the screen IS, in any language. A state change
        // carries the activity or dialog class; a content change carries a view class, so the last state
        // change's class is kept and used only while the same package is in front.
        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            val pkgOfEvent = event.packageName?.toString()
            if (pkgOfEvent != null) event.className?.toString()?.let { lastClassByPkg[pkgOfEvent] = it }
            // Antigravity's Flip4 pass (#817): a soft keyboard's state change arrives with the IME's package, so
            // `pkgOfEvent` is the IME — not the page under it. Taking the latch package from the event meant an IME
            // window popping up inside Settings cleared `specialAccessLatch` (turning a held grant back into "the
            // parent is granting it") and reset the location latch the same way. The foreground application package
            // is the one whose page is in front, so it is what the latches read.
            val latchPkg = com.familyshield.agent.receivers.AccessibilityOffPolicy.latchPackage(pkg, pkgOfEvent)
            if (settingsTeardownState == null &&
                GuardDismissSettlePolicy.shouldClearOnWindowChange(latchPkg, guardedPackage, packageName)
            ) {
                guardedScreen = TamperScreen.NONE
                guardedPackage = null
            }
            // Issue #1539: leaving PermissionController evicts its stale cached class; leaving both OSRA and
            // PermissionController (e.g. Home/Settings) also ends any pending own-permission-prompt window.
            if (TamperScreenPolicy.shouldClearPermissionControllerClass(latchPkg)) {
                clearPermissionControllerClasses()
            }
            if (TamperScreenPolicy.shouldEndOwnPermissionPrompt(latchPkg, packageName)) {
                TamperState.endOwnPermissionPrompt()
            }
            // R2 (Antigravity's re-review): latch the grant on ENTERING a PermissionController window and clear it
            // on entering any other window, so a grant made inside that page cannot trip the gate on the content
            // change that follows the tap. The field was declared and read but never written before this.
            permissionWindowLocationActive = com.familyshield.agent.receivers.AccessibilityOffPolicy.nextLatch(
                previous = permissionWindowLocationActive,
                packageName = latchPkg,
                grantedNow = { locationGrantedNow() },
            )
            specialAccessLatch = com.familyshield.agent.receivers.AccessibilityOffPolicy.nextSpecialAccessLatch(
                previous = specialAccessLatch,
                packageName = latchPkg,
                settingsPackage = "com.android.settings",
                heldNow = { specialAccessHeld() },
            )
        }
        // After a final end the app may be removed like any other, so nothing guards these screens.
        if (!settings.isManagedWhenAlreadyActiveSync() || consentState.removalReleased()) {
            clearGuardBackstop()
            return
        }
        // Issue #1174 (path 1): never block Settings changes while initial required grants are incomplete.
        if (requiredGrantsIncompleteForPairedDevice()) {
            clearGuardBackstop()
            return
        }
        // #1717: while tearing down a dismissed Settings/MIUI task underneath our opaque cover,
        // advance teardown on window changes and never re-launch the gate or bump the attempt count.
        val activeTeardown = settingsTeardownState
        if (activeTeardown != null) {
            val teardownNow = System.currentTimeMillis()
            if (SettingsTaskTeardownPolicy.shouldSuppressGuard(activeTeardown, pkg, teardownNow)) {
                if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
                    advanceSettingsTaskTeardown(pkg)
                }
                return
            }
            if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED &&
                pkg != null && pkg != packageName
            ) {
                advanceSettingsTaskTeardown(pkg)
            }
        }
        // #1530: a launcher's own "Uninstall “OSRA”?" dialog. Only state changes (a dialog opening), so scrolling the
        // home screen never makes the guard read its texts.
        val launcherPkg = event.packageName?.toString()
        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED && LauncherUninstallPolicy.isLauncher(launcherPkg)) {
            val texts = ArrayList<CharSequence?>(32)
            event.text?.let { texts.addAll(it) }
            event.contentDescription?.let { texts.add(it) }
            event.source?.let { node ->
                try {
                    collectTexts(node, texts, 0)
                } finally {
                    runCatching { node.recycle() }
                }
            }
            val screen = LauncherUninstallPolicy.classifyWindow(
                packageName = launcherPkg,
                texts = texts,
                agentLabels = agentLabels(),
                windowClass = event.className?.toString(),
            )
            if (screen != TamperScreen.NONE) guardLauncherUninstall(screen, launcherPkg, event.windowId)
            return
        }
        if (!TamperScreenPolicy.mayHostProtectionScreen(pkg)) return
        val now = System.currentTimeMillis()
        // #533 review: suppress only while the gate is in front or still coming up — never while the guarded
        // screen is back in front of a gate that has gone away (Recents → Settings inside the old 1.5 s).
        // osra-security#7: and never while the gate shares the screen, nor for a window it was not opened over.
        val newWindow = event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED && event.windowId != guardedWindowId
        if (GuardDebouncePolicy.suppress(
                now, lastGuardMs, GuardGateState.showing, GuardGateState.resumedSince(lastGuardMs),
                gateMultiWindow = GuardGateState.multiWindow, newWindow = newWindow,
            )
        ) return
        // Antigravity's Flip4 pass (#817) + #1539: use the current TYPE_WINDOW_STATE_CHANGED event's
        // class directly when it matches the foreground package, falling back to lastClassByPkg[pkg]
        // on content changes / IME state changes so a stale setup-time class never shadows the prompt.
        val windowClass = TamperScreenPolicy.resolveWindowClass(
            foregroundPkg = pkg,
            isWindowStateChanged = event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED,
            eventPkg = event.packageName?.toString(),
            eventClass = event.className?.toString(),
            cachedClassForForeground = pkg?.let { lastClassByPkg[it] },
        )
        val (root, rootPkg) = rootForProtectionPackage(pkg)
        if (root == null) {
            if (rootPkg != null && !TamperScreenPolicy.shouldClassifyWindowRoot(pkg, rootPkg)) {
                Log.i(TAG, TamperScreenPolicy.formatGuardTransitionSkipLog(pkg, rootPkg, windowClass))
            }
            return
        }
        val texts = ArrayList<CharSequence?>(64)
        val windowTitle = runCatching { root.window?.title }.getOrNull()
        try {
            collectTexts(root, texts, 0)
        } finally {
            // Issue #175: the node is a native allocation on API 26–32; recycle it whether or not the
            // classification below throws.
            runCatching { root.recycle() }
        }
        val classification = TamperScreenPolicy.classifyWithReason(
            packageName = pkg,
            texts = texts,
            agentLabel = getString(com.familyshield.agent.R.string.app_name),
            adminLabel = getString(com.familyshield.agent.R.string.device_admin_label),
            agentPackage = packageName,
            ourAdminActive = deviceAdmin.isAdminActive(),
            windowClass = windowClass,
            // Fable's B2 on #813: our own accessibility description, which no other app's page carries.
            agentServiceDescription = getString(com.familyshield.agent.R.string.accessibility_description),
            ourLocationActive = permissionWindowLocationActive ?: locationGrantedNow(),
            ourSpecialAccess = specialAccessLatch ?: specialAccessHeld(),
            filterProtectionActive = !consentState.isPaused() && VpnState.isEnabled(this),
            ownVpnConsentPending = VpnState.hasPendingOwnConsent(),
            ownPermissionPromptPending = TamperState.hasPendingOwnPermissionPrompt(),
            vpnServiceNames = com.familyshield.agent.security.VpnServiceName.onPageOf(pkg, this),
            windowTitle = windowTitle,
            batteryList = com.familyshield.agent.setup.BatteryListPage.of(this),
            batteryPagesOpen = com.familyshield.agent.setup.BatteryWayOut.pagesOpen(this),
        )
        val screen = classification.screen
        if (screen == TamperScreen.PRIVATE_DNS && !com.familyshield.agent.vpn.VpnState.isEnabled(this)) {
            clearGuardBackstop()
            return // no filter to bypass yet
        }
        val deviceId = settings.deviceIdSync()
        val setupCompleted = com.familyshield.agent.setup.SetupCompletionStore.isCompletedForDevice(this, deviceId)
        if (!AccessibilityGuardPinGate.shouldGuardScreen(
                screen = screen,
                pinStore = pinStore,
                deviceId = deviceId,
                setupCompleted = setupCompleted,
                graceUntilMs = TamperState.graceUntil(this),
                nowMs = now,
            )
        ) {
            clearGuardBackstop()
            return
        }
        if (GuardDismissSettlePolicy.shouldIgnoreTeardown(
                nowMs = now,
                lastGuardMs = lastGuardMs,
                dismissedHomeMs = GuardGateState.lastDismissedHomeMs,
                guardedScreen = guardedScreen,
                guardedPackage = guardedPackage,
                currentScreen = screen,
                currentPackage = pkg,
                gateMultiWindow = GuardGateState.multiWindow,
                explicitUserTrigger = false,
            )
        ) return
        Log.i(
            TAG,
            TamperScreenPolicy.formatGuardDecisionLog(
                classification = classification,
                packageName = pkg,
                rootPackageName = rootPkg,
                windowClass = windowClass,
                source = "active",
            ),
        )
        lastGuardMs = now
        guardedWindowId = event.windowId
        guardedScreen = screen
        guardedPackage = pkg
        val guardSignature = "${pkg.orEmpty()}:${screen.name}:${event.windowId}"
        val guardBackstop = com.familyshield.agent.setup.MiuiLaunchBackstopPolicy.decide(
            enabled = com.familyshield.agent.ui.theme.ChildUxFlags.miuiLockBackstopEnabled,
            manufacturer = android.os.Build.MANUFACTURER,
            retryDecision = guardRetryBudget.attempt(guardSignature),
        )
        applyMiuiBackstop(
            cover = guardBackstopCover,
            surface = com.familyshield.agent.setup.MiuiBackstopSurface.GUARD,
            decision = guardBackstop,
        )
        stepIn(screen, pkg, now)
    }

    /**
     * Closing-window transition guard (#1206 7607083461): returns an accessibility root belonging to
     * [expectedPkg] (caller recycles) together with the observed root package name. Checks
     * [rootInActiveWindow] first; if that root already belongs to a different package (e.g. a closing
     * Settings page handing focus to another app, or an IME overlay), scans [windows] for a live
     * `TYPE_APPLICATION` window matching [expectedPkg]. Returns `(null, activePkg)` when [expectedPkg]
     * is no longer on screen so foreign texts are never classified under [expectedPkg].
     */
    private fun rootForProtectionPackage(expectedPkg: String?): Pair<AccessibilityNodeInfo?, String?> {
        if (expectedPkg.isNullOrBlank()) return null to null
        val active = runCatching { rootInActiveWindow }.getOrNull()
        var activePkg: String? = null
        if (active != null) {
            activePkg = runCatching { active.packageName?.toString() }.getOrNull()
            if (TamperScreenPolicy.shouldClassifyWindowRoot(expectedPkg, activePkg)) {
                return active to activePkg
            }
            runCatching { active.recycle() }
        }
        var matched: AccessibilityNodeInfo? = null
        for (window in runCatching { windows }.getOrNull().orEmpty()) {
            try {
                if (matched == null && window.type == AccessibilityWindowInfo.TYPE_APPLICATION) {
                    val wRoot = runCatching { window.root }.getOrNull()
                    if (wRoot != null) {
                        val wPkg = runCatching { wRoot.packageName?.toString() }.getOrNull()
                        if (wPkg == expectedPkg) {
                            matched = wRoot
                        } else {
                            runCatching { wRoot.recycle() }
                        }
                    }
                }
            } finally {
                runCatching { window.recycle() }
            }
        }
        return if (matched != null) matched to expectedPkg else null to activePkg
    }

    /** The names our launcher icon and dialogs can carry: the installed label and the app name. */
    private fun agentLabels(): List<String> = listOfNotNull(
        runCatching { applicationInfo.loadLabel(packageManager)?.toString() }.getOrNull(),
        getString(com.familyshield.agent.R.string.app_name),
    ).distinct()

    /**
     * #1530 signal 2: a long-press on our icon in a launcher arms the tracker; a tap on that launcher's "Uninstall"
     * within [LauncherUninstallPolicy.LONG_PRESS_WINDOW_MS] steps in exactly like the package installer's screen.
     */
    private fun onLauncherViewEvent(event: AccessibilityEvent) {
        val pkg = event.packageName?.toString()
        if (!LauncherUninstallPolicy.isLauncher(pkg)) return
        val texts = ArrayList<CharSequence?>(4)
        event.text?.let { texts.addAll(it) }
        event.contentDescription?.let { texts.add(it) }
        val now = System.currentTimeMillis()
        if (event.eventType == AccessibilityEvent.TYPE_VIEW_LONG_CLICKED) {
            val labels = agentLabels()
            if (texts.any { LauncherUninstallPolicy.isOurIcon(it?.toString(), labels) }) {
                guardedScreen = TamperScreen.NONE
                guardedPackage = null
            }
            launcherUninstall.onLongClick(pkg, texts, labels, now)
            return
        }
        val screen = launcherUninstall.onClick(pkg, texts, now)
        if (screen != TamperScreen.NONE && settings.isManagedWhenAlreadyActiveSync() && !requiredGrantsIncompleteForPairedDevice()) {
            guardLauncherUninstall(screen, pkg, event.windowId, explicitUserTrigger = true)
        }
    }

    /** The guard's usual checks (PIN set, no grace window, debounce), then [stepIn]. */
    private fun guardLauncherUninstall(
        screen: TamperScreen,
        pkg: String?,
        windowId: Int,
        explicitUserTrigger: Boolean = false,
    ) {
        val now = System.currentTimeMillis()
        val deviceId = settings.deviceIdSync()
        val setupCompleted = com.familyshield.agent.setup.SetupCompletionStore.isCompletedForDevice(this, deviceId)
        if (!AccessibilityGuardPinGate.shouldGuardScreen(
                screen = screen,
                pinStore = pinStore,
                deviceId = deviceId,
                setupCompleted = setupCompleted,
                graceUntilMs = TamperState.graceUntil(this),
                nowMs = now,
            )
        ) return
        if (GuardDebouncePolicy.suppress(
                now, lastGuardMs, GuardGateState.showing, GuardGateState.resumedSince(lastGuardMs),
                gateMultiWindow = GuardGateState.multiWindow, newWindow = windowId != guardedWindowId,
            )
        ) return
        if (GuardDismissSettlePolicy.shouldIgnoreTeardown(
                nowMs = now,
                lastGuardMs = lastGuardMs,
                dismissedHomeMs = GuardGateState.lastDismissedHomeMs,
                guardedScreen = guardedScreen,
                guardedPackage = guardedPackage,
                currentScreen = screen,
                currentPackage = pkg,
                gateMultiWindow = GuardGateState.multiWindow,
                explicitUserTrigger = explicitUserTrigger,
            )
        ) return
        lastGuardMs = now
        guardedWindowId = windowId
        guardedScreen = screen
        guardedPackage = pkg
        stepIn(screen, pkg, now)
    }

    /** Opens the PIN gate over [screen] and tells the parent (one alert per five-minute window). */
    private fun stepIn(screen: TamperScreen, pkg: String?, now: Long) {
        // #484 (Flip4, 1 Nov): no global Back action before the gate any more. BACK is asynchronous, so it
        // landed either on the protection screen (closing it, the gate then over the list behind it) or on
        // the gate itself (whose back is "Go back", so the child was sent Home) — three end states across
        // three runs. The gate now always opens over the screen it guards: every way out without the PIN
        // is TamperGuardActivity.goHome(), and a correct PIN returns the parent to what they opened. The
        // accessibility service is exempt from the background-launch rule, so the gate does not depend on
        // BACK having cleared the screen first.
        startActivity(
            Intent(this, TamperGuardTaskActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                .putExtra(TamperGuardActivity.EXTRA_REASON, TamperGuardActivity.REASON_SETTINGS),
        )
        val screenKey = screen.name.lowercase()
        // #1085 (Ahmed, Redmi / MIUI 14): MIUI emits two window-state events with distinct windowIds
        // 220–420 ms apart for one App-info / Accessibility open before TamperGuardTaskActivity has
        // resumed. We still launch the gate above (osra-security#7), but do not double-count the
        // same opening burst.
        if (GuardAttemptWindow.isSameOpeningBurst(
                nowMs = now,
                lastCountedMs = lastCountedGuardMs,
                lastCountedScreen = lastCountedGuardScreen,
                lastCountedPackage = lastCountedGuardPackage,
                currentScreen = screenKey,
                currentPackage = pkg,
                gateResumedSinceLastCount = GuardGateState.resumedSince(lastCountedGuardMs),
                gateMultiWindow = GuardGateState.multiWindow,
            )
        ) return
        lastCountedGuardMs = now
        lastCountedGuardScreen = screenKey
        lastCountedGuardPackage = pkg
        // Issue #227: one alert per five-minute window. The window start and count are persisted
        // before enqueueing, so a failed POST cannot lose the attempt and the next guard retry
        // increments from the stored count instead of opening a new alert.
        val attempt = GuardAttemptWindow.record(TamperState.guardAttemptWindow(this), now, screen.name.lowercase())
        TamperState.setGuardAttemptWindow(this, attempt.state)
        // Ahmed's 1499 fail 5: the queued job alone never ran while WorkManager's network constraint was stuck
        // (osra-security#78 7410978228). Same enqueue, plus the bounded direct POST that shares its dedupe key.
        TamperAlertWorker.enqueueAndPostGuardTriggeredImmediately(
            this,
            detail = "Screen: ${screen.name.lowercase()} in $pkg",
            window = attempt.state,
        )
    }

    /**
     * osra-security#7: a protection screen that shares the screen with another window (split screen, a pop-up
     * or freeform window) is covered by an accessibility overlay over its bounds, which is above every
     * application window, until it is gone or a parent PIN starts the grace window ([GuardCoverPolicy]). The gate
     * alone cannot do this: it refuses to share the screen, and One UI keeps pop-ups above it. Every visible
     * application window is judged, not only the active one: in split screen the other half holds focus.
     */
    private fun coverSharedProtectionScreens() {
        if (settingsTeardownState != null) return
        if (!settings.isManagedWhenAlreadyActiveSync()) return removeGuardCover()
        // Issue #1174 (path 1): never cover shared protection screens while initial required grants are incomplete.
        if (requiredGrantsIncompleteForPairedDevice()) return removeGuardCover()
        val now = System.currentTimeMillis()
        val deviceId = settings.deviceIdSync()
        val setupCompleted = com.familyshield.agent.setup.SetupCompletionStore.isCompletedForDevice(this, deviceId)
        val guardActive = AccessibilityGuardPinGate.isGuardCoverActive(
            pinStore = pinStore,
            deviceId = deviceId,
            setupCompleted = setupCompleted,
            graceUntilMs = TamperState.graceUntil(this),
            nowMs = now,
        )
        if (!guardActive) return removeGuardCover()
        val all = runCatching { windows }.getOrNull().orEmpty()
        val found = ArrayList<GuardWindow>(4)
        var firstScreen = TamperScreen.NONE
        var firstPkg: String? = null
        var firstClassification = com.familyshield.agent.security.TamperClassification(TamperScreen.NONE)
        var firstWindowClass: String? = null
        try {
            val apps = all.filter { runCatching { it.type == AccessibilityWindowInfo.TYPE_APPLICATION }.getOrDefault(false) }
            if (apps.size < 2) return removeGuardCover()
            for (window in apps) {
                val root = runCatching { window.root }.getOrNull() ?: continue
                try {
                    val pkg = runCatching { root.packageName?.toString() }.getOrNull()
                    var classification = com.familyshield.agent.security.TamperClassification(TamperScreen.NONE)
                    var screen = TamperScreen.NONE
                    var paneClass: String? = null
                    if (TamperScreenPolicy.mayHostProtectionScreen(pkg)) {
                        val texts = ArrayList<CharSequence?>(64)
                        collectTexts(root, texts, 0)
                        // The class of the window's own package, kept per package: the last state change may have
                        // been the soft keyboard's (Antigravity's Flip4 pass, #817), which must not erase this.
                        // `isActive` still gates it: an inactive pane does not borrow the active window's class.
                        paneClass = if (runCatching { window.isActive }.getOrDefault(false)) {
                            pkg?.let { lastClassByPkg[it] }
                        } else {
                            null
                        }
                        classification = TamperScreenPolicy.classifyWithReason(
                            packageName = pkg,
                            texts = texts,
                            agentLabel = getString(com.familyshield.agent.R.string.app_name),
                            adminLabel = getString(com.familyshield.agent.R.string.device_admin_label),
                            agentPackage = packageName,
                            ourAdminActive = deviceAdmin.isAdminActive(),
                            windowClass = paneClass,
                            // R3: without this the cover path never saw the description and every split-screen
                            // pane of our accessibility page stayed unclassified.
                            agentServiceDescription = getString(com.familyshield.agent.R.string.accessibility_description),
                            ourLocationActive = permissionWindowLocationActive ?: locationGrantedNow(),
                            ourSpecialAccess = specialAccessLatch ?: specialAccessHeld(),
                            filterProtectionActive = !consentState.isPaused() && VpnState.isEnabled(this),
                            ownVpnConsentPending = VpnState.hasPendingOwnConsent(),
                            ownPermissionPromptPending = TamperState.hasPendingOwnPermissionPrompt(),
                            vpnServiceNames = com.familyshield.agent.security.VpnServiceName.onPageOf(pkg, this),
                            windowTitle = runCatching { window.title }.getOrNull(),
                            batteryList = com.familyshield.agent.setup.BatteryListPage.of(this),
                        )
                        screen = classification.screen
                        if (screen == TamperScreen.PRIVATE_DNS && !com.familyshield.agent.vpn.VpnState.isEnabled(this)) {
                            screen = TamperScreen.NONE
                            classification = com.familyshield.agent.security.TamperClassification(TamperScreen.NONE)
                        }
                    }
                    if (screen != TamperScreen.NONE && firstScreen == TamperScreen.NONE) {
                        firstScreen = screen
                        firstPkg = pkg
                        firstClassification = classification
                        firstWindowClass = paneClass
                    }
                    val bounds = runCatching {
                        val r = android.graphics.Rect()
                        window.getBoundsInScreen(r)
                        WindowBounds(r.left, r.top, r.right, r.bottom)
                    }.getOrNull()
                    found.add(GuardWindow(protected = screen != TamperScreen.NONE, bounds = bounds))
                } finally {
                    runCatching { root.recycle() }
                }
            }
        } finally {
            all.forEach { runCatching { it.recycle() } }
        }
        val next = GuardCoverPolicy.cover(found, guardActive)
        val previous = guardCoverBounds
        guardCover.update(next)
        guardCoverBounds = next
        if (GuardCoverPolicy.stepIn(previous, next)) {
            Log.i(
                TAG,
                TamperScreenPolicy.formatGuardDecisionLog(
                    classification = firstClassification,
                    packageName = firstPkg,
                    rootPackageName = firstPkg,
                    windowClass = firstWindowClass,
                    source = "cover",
                ),
            )
            Log.i(TAG, "guard cover over a protection screen sharing the screen (osra-security#7)")
            lastGuardMs = now
            stepIn(firstScreen, firstPkg, now)
        }
    }

    private fun clearPermissionControllerClasses() {
        lastClassByPkg.keys.removeAll { TamperScreenPolicy.isPermissionControllerPackage(it) }
    }

    private fun removeGuardCover() {
        if (guardCoverBounds == null) return
        guardCover.remove()
        guardCoverBounds = null
    }

    /**
     * #1717: synchronously covers the screen with an opaque `TYPE_ACCESSIBILITY_OVERLAY` and starts
     * popping the matched protected Settings/MIUI page out of its task before sending the phone Home.
     * Returns `false` if teardown does not apply or the cover cannot be attached, letting
     * `TamperGuardActivity.goHome()` fall back immediately to launching Home directly.
     */
    internal fun startSettingsTaskTeardownOnDismiss(): Boolean {
        if (!isRunning) return false
        val targetPkg = guardedPackage
        if (!SettingsTaskTeardownPolicy.shouldStartTeardown(
                guardedScreen = guardedScreen,
                guardedPackage = targetPkg,
                gateMultiWindow = GuardGateState.multiWindow,
            )
        ) {
            return false
        }
        val pkg = targetPkg ?: return false
        if (!showSettingsTeardownCover()) return false
        cancelSettingsTeardownTimers()
        val now = System.currentTimeMillis()
        settingsTeardownState = SettingsTaskTeardownPolicy.State(
            targetPackage = pkg,
            startedAtMs = now,
        )
        val deadline = Runnable { finishSettingsTaskTeardown(sendHome = true) }
        settingsTeardownDeadlineRunnable = deadline
        main.postDelayed(deadline, SettingsTaskTeardownPolicy.MAX_TEARDOWN_MS)
        scheduleSettingsTeardownStep(SettingsTaskTeardownPolicy.INITIAL_STEP_DELAY_MS)
        return true
    }

    private fun showSettingsTeardownCover(): Boolean {
        settingsTeardownCoverReleaseRunnable?.let { main.removeCallbacks(it) }
        settingsTeardownCoverReleaseRunnable = null
        if (settingsTeardownCoverView != null) return true
        val wm = getSystemService(android.view.WindowManager::class.java) ?: return false
        val cover = android.view.View(this).apply { setBackgroundColor(GuardPageLook.pageColor(resources.configuration)) }
        val params = android.view.WindowManager.LayoutParams(
            android.view.WindowManager.LayoutParams.MATCH_PARENT,
            android.view.WindowManager.LayoutParams.MATCH_PARENT,
            android.view.WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            android.view.WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                android.view.WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            android.graphics.PixelFormat.OPAQUE,
        )
        return runCatching {
            wm.addView(cover, params)
            settingsTeardownCoverView = cover
            true
        }.onFailure { err ->
            Log.w(TAG, "settings task teardown cover: add failed (#1717)", err)
        }.getOrDefault(false)
    }

    private fun removeSettingsTeardownCover() {
        settingsTeardownCoverReleaseRunnable?.let { main.removeCallbacks(it) }
        settingsTeardownCoverReleaseRunnable = null
        val cover = settingsTeardownCoverView ?: return
        settingsTeardownCoverView = null
        runCatching {
            getSystemService(android.view.WindowManager::class.java)?.removeViewImmediate(cover)
        }.onFailure { err ->
            Log.w(TAG, "settings task teardown cover: remove failed (#1717)", err)
        }
    }

    private fun cancelSettingsTeardownTimers() {
        settingsTeardownStepRunnable?.let { main.removeCallbacks(it) }
        settingsTeardownStepRunnable = null
        settingsTeardownDeadlineRunnable?.let { main.removeCallbacks(it) }
        settingsTeardownDeadlineRunnable = null
    }

    private fun scheduleSettingsTeardownStep(delayMs: Long) {
        settingsTeardownStepRunnable?.let { main.removeCallbacks(it) }
        val step = Runnable {
            settingsTeardownStepRunnable = null
            advanceSettingsTaskTeardown()
        }
        settingsTeardownStepRunnable = step
        main.postDelayed(step, delayMs)
    }

    private fun advanceSettingsTaskTeardown(hintPackage: String? = null) {
        val state = settingsTeardownState ?: return
        val now = System.currentTimeMillis()
        val root = runCatching { rootInActiveWindow }.getOrNull()
        val activePkg = try {
            runCatching { root?.packageName?.toString() }.getOrNull() ?: hintPackage
        } finally {
            // root recycled below after classification
        }
        var classified = TamperScreen.NONE
        val hasRoot = root != null
        try {
            if (root != null && activePkg == state.targetPackage) {
                val texts = ArrayList<CharSequence?>(64)
                collectTexts(root, texts, 0)
                classified = TamperScreenPolicy.classify(
                    packageName = activePkg,
                    texts = texts,
                    agentLabel = getString(com.familyshield.agent.R.string.app_name),
                    adminLabel = getString(com.familyshield.agent.R.string.device_admin_label),
                    agentPackage = packageName,
                    ourAdminActive = deviceAdmin.isAdminActive(),
                    windowClass = lastClassByPkg[activePkg],
                    agentServiceDescription = getString(com.familyshield.agent.R.string.accessibility_description),
                    ourLocationActive = permissionWindowLocationActive ?: locationGrantedNow(),
                    ourSpecialAccess = specialAccessLatch ?: specialAccessHeld(),
                    filterProtectionActive = !consentState.isPaused() && VpnState.isEnabled(this),
                    ownVpnConsentPending = VpnState.hasPendingOwnConsent(),
                    ownPermissionPromptPending = TamperState.hasPendingOwnPermissionPrompt(),
                    vpnServiceNames = com.familyshield.agent.security.VpnServiceName.onPageOf(activePkg, this),
                )
                if (classified == TamperScreen.PRIVATE_DNS && !com.familyshield.agent.vpn.VpnState.isEnabled(this)) {
                    classified = TamperScreen.NONE
                }
            }
        } finally {
            runCatching { root?.recycle() }
        }
        when (
            SettingsTaskTeardownPolicy.nextStep(
                state = state,
                activePackage = activePkg,
                ownPackage = packageName,
                hasRootNode = hasRoot,
                classifiedScreen = classified,
                nowMs = now,
            )
        ) {
            SettingsTaskTeardownPolicy.StepDecision.WAIT -> {
                scheduleSettingsTeardownStep(SettingsTaskTeardownPolicy.STEP_POLL_DELAY_MS)
            }
            SettingsTaskTeardownPolicy.StepDecision.SEND_BACK -> {
                settingsTeardownState = state.copy(
                    stepsSent = state.stepsSent + 1,
                    lastBackSentAtMs = now,
                )
                val dispatched = runCatching { performGlobalAction(GLOBAL_ACTION_BACK) }.getOrDefault(false)
                if (!dispatched) {
                    finishSettingsTaskTeardown(sendHome = true)
                } else {
                    scheduleSettingsTeardownStep(SettingsTaskTeardownPolicy.STEP_POLL_DELAY_MS)
                }
            }
            SettingsTaskTeardownPolicy.StepDecision.FINISH_HOME -> {
                finishSettingsTaskTeardown(sendHome = true)
            }
        }
    }

    private fun finishSettingsTaskTeardown(sendHome: Boolean) {
        cancelSettingsTeardownTimers()
        val clearedPkg = settingsTeardownState?.targetPackage
        settingsTeardownState = null
        if (clearedPkg != null) {
            lastClassByPkg.remove(clearedPkg)
        }
        if (sendHome) {
            // Keep guardedScreen/guardedPackage until Home takes foreground so GuardDismissSettlePolicy
            // absorbs any trailing window event during the Home animation, and clears early once Home arrives.
            GuardGateState.lastDismissedHomeMs = System.currentTimeMillis()
            runCatching {
                startActivity(
                    Intent(Intent.ACTION_MAIN)
                        .addCategory(Intent.CATEGORY_HOME)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
            }.onFailure { err ->
                Log.w(TAG, "settings task teardown home launch failed (#1717)", err)
            }
            settingsTeardownCoverReleaseRunnable?.let { main.removeCallbacks(it) }
            val release = Runnable { removeSettingsTeardownCover() }
            settingsTeardownCoverReleaseRunnable = release
            main.postDelayed(release, SettingsTaskTeardownPolicy.COVER_RELEASE_DELAY_MS)
        } else if (clearedPkg != null && guardedPackage == clearedPkg) {
            guardedScreen = TamperScreen.NONE
            guardedPackage = null
        }
    }

    private var lastReraiseMs = 0L

    /**
     * Plan 1.3: a parent's lock/pause survives a swipe from Recents, a Home press and a reboot because
     * the overlay is re-raised the moment any other window is in front while [LockState] is active
     * (phone calls and the system UI excepted, see [LockEnforcementPolicy]).
     *
     * Issue #175: "in front" now includes a blocked app that is **visible but not active** — the
     * other half of a split screen, or a PiP video over the launcher. The retry budget bounds the
     * case where the platform keeps that window above the overlay; the overlay activities are
     * declared `resizeableActivity="false"` so the system launches them full-screen and leaves split.
     */
    private fun resolveOwnLockWindowClass(): String? {
        lastClassByPkg[packageName]?.let { return it }
        if (!com.familyshield.agent.commands.LockActivity.isShowing &&
            !Ringer.isRinging &&
            !GuardGateState.showing &&
            !SosActivity.isOpenOrOpening
        ) {
            return LockEnforcementPolicy.UNKNOWN_OWN_WINDOW_CLASS
        }
        return null
    }

    private fun onUserPresentLockCheck() {
        val mode = effectiveLockMode()
        if (!LockEnforcementPolicy.isLockingMode(mode)) return
        if (getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked == true) return
        if (waitsForSosAfterDark()) return
        lockRetryBudget.reset()
        lastReraiseMs = 0L
        val snapshot = windowSnapshot()
        if (waitsForDialer(snapshot)) return
        val alwaysAllowed = rules.cachedRules()?.alwaysAllowedApps?.toSet().orEmpty()
        val inCall = runCatching {
            getSystemService(android.telecom.TelecomManager::class.java)?.isInCall == true
        }.getOrDefault(false)
        if (!LockEnforcementPolicy.shouldRaiseOnUserPresent(
                mode = mode,
                snapshot = snapshot,
                ownPackage = packageName,
                facts = packageFacts,
                alwaysAllowedPackages = alwaysAllowed,
                ownWindowClass = resolveOwnLockWindowClass(),
                lockScreenShowing = com.familyshield.agent.commands.LockActivity.isShowing,
                protectedOwnScreenShowing = GuardGateState.showing || SosActivity.isOpenOrOpening && !childLeftSos(snapshot),
                callRinging = calls.isRinging(),
                inCall = inCall,
                alarmRinging = Ringer.isRinging,
            )
        ) {
            return
        }
        lastReraiseMs = System.currentTimeMillis()
        val lastReported = LockEnforcementPolicy.lastReportedApp(
            lastSeenMsByPkg, packageName, com.familyshield.agent.commands.LockActivity.dialerOpening.tappedUptimeMs,
        )
        Log.i(
            TAG,
            "Lock starts, own look: ${LockEnforcementPolicy.describe(snapshot, packageName, packageFacts)}, " +
                "last report: ${LockEnforcementPolicy.kindOf(lastReported, packageName, packageFacts)}",
        )
        startActivity(
            Intent(this, com.familyshield.agent.commands.LockActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                .putExtra(com.familyshield.agent.commands.LockActivity.EXTRA_MODE, mode)
                .apply {
                    val left = SosActivity.pausedAtMs
                    if (SosActivity.isOpenOrOpening && left != null) {
                        putExtra(com.familyshield.agent.commands.LockActivity.EXTRA_SOS_LEFT_AT_MS, left)
                    }
                },
        )
    }

    /**
     * What was held back for SOS or a dialer comes back without waiting for the next event: the screen can stay as it
     * is from here on, and then there is none. Our screens light the phone up, so on a dark one this waits: the child
     * may have switched it off to hide that they asked for help.
     */
    private fun lookAgain() {
        lookWhenUnlocked = isDarkOrLocked()
        if (lookWhenUnlocked || waitsForSosAfterDark()) return
        // The window list is cached between events; the answer must be what is on screen now.
        if (android.os.Build.VERSION.SDK_INT >= 33) runCatching { clearCache() }
        onUserPresentLockCheck()
        if (consentState.isPaused()) return
        val snapshot = windowSnapshot()
        if (enforceLocationOffBlock(snapshot, foreground = null, event = null) || enforceFilterRecovery(snapshot, null)) return
        if (isEffectiveLockActive() || Ringer.isRinging || GuardGateState.showing) return
        enforceVisibleBlocks(snapshot, snapshot.activePackage)
    }

    /**
     * Android tells us that the phone is unlocked a moment before the screen that was in front is back. If that is SOS,
     * the child must see it again and not Lock, so we look again when its time is over. That is for SOS only: with
     * Home or another app in front the wait ends, and their own events never wait.
     */
    private fun waitsForSosAfterDark(): Boolean {
        if (isDarkOrLocked()) return false
        val remainingMs = SosActivity.comesBackWithinMs()
        if (remainingMs == 0L) return false
        val inFront = windowSnapshot().activePackage
        if (!inFront.isNullOrBlank() && inFront != packageName && inFront != "com.android.systemui") {
            Log.i(TAG, "no wait for SOS after dark: something else is in front")
            SosActivity.endWaitAfterDark()
            return false
        }
        main.removeCallbacks(sosHoldOver)
        main.postDelayed(sosHoldOver, remainingMs)
        return true
    }

    /**
     * SOS left the front. The first event of what came instead can take a second, so we look ourselves for a moment. While a
     * countdown holds our screens back we look until that is over: the child can open another app later, and it may be quiet.
     */
    private fun checkSosLeft() {
        val pausedAt = SosActivity.pausedAtMs ?: return
        val locked = isEffectiveLockActive()
        val held = SosActivity.isOpenOrOpening
        if (SosActivity.isResumed || isDarkOrLocked() || !locked && !held ||
            !held && SystemClock.uptimeMillis() - pausedAt > SOS_LEFT_LOOK_MS
        ) return
        val lookedAt = SystemClock.uptimeMillis()
        val fresh = android.os.Build.VERSION.SDK_INT >= 33 && runCatching { clearCache() }.getOrDefault(false)
        val snapshot = windowSnapshot()
        // Without the cache the name in front is from now, as good as an event of that app.
        if (fresh) snapshot.activePackage?.let { lastSeenMsByPkg[it] = lookedAt }
        val left = childLeftSos(snapshot)
        if (left && locked) enforceLockState(snapshot, snapshot.activePackage)
        if (left && !locked && !consentState.isPaused()) enforceVisibleBlocks(snapshot, snapshot.activePackage, windowsReadAgain = fresh)
        // Not over with the first app: the countdown still holds our screens back when the child is on the home screen again.
        if (!left || held && !SosActivity.canBeLeft) {
            main.postDelayed(sosLeftCheck, SOS_LEFT_CHECK_MS)
        }
    }

    /** The screen is on again. */
    private fun lookAgainAfterDark() {
        if (!lookWhenUnlocked) return
        main.removeCallbacks(sosHoldOver)
        main.post(sosHoldOver)
    }

    private fun isDarkOrLocked(): Boolean =
        getSystemService(android.os.PowerManager::class.java)?.isInteractive == false ||
            getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked == true

    /** A dialer opened from Lock or the location screen is about to be in front. We look again until it is. */
    private fun waitsForDialer(snapshot: WindowSnapshot): Boolean {
        val opening = com.familyshield.agent.commands.LockActivity.dialerOpening
        val remainingMs = opening.remainingMs(SystemClock.elapsedRealtime())
        if (LockEnforcementPolicy.isDialerInFront(snapshot, packageFacts)) {
            if (opening.seen(SystemClock.elapsedRealtime())) {
                // Android does not always tell us about the dialer itself, so seeing it counts as its report.
                snapshot.activePackage?.let { lastSeenMsByPkg[it] = maxOf(lastSeenMsByPkg[it] ?: 0L, snapshotAtMs) }
            }
            if (remainingMs > 0L) {
                // The child can leave the dialer at once, and with the panel open Android may not tell us.
                Log.i(TAG, "the dialer is in front, one more look when the wait would be over")
                main.removeCallbacks(dialerCheck)
                main.postDelayed(dialerCheck, remainingMs)
            }
            return false
        }
        if (remainingMs == 0L || !LockEnforcementPolicy.mayWaitForDialer(snapshot, packageName, packageFacts)) {
            if (!dialerBehindPanel(snapshot)) return false
            main.removeCallbacks(dialerCheck)
            val panelMs = opening.panelRemainingMs(SystemClock.elapsedRealtime())?.takeIf { it > 0L } ?: DIALER_CHECK_MS
            main.postDelayed(dialerCheck, minOf(panelMs, DIALER_CHECK_MS))
            return true
        }
        main.removeCallbacks(dialerCheck)
        main.postDelayed(dialerCheck, minOf(remainingMs, DIALER_CHECK_MS))
        return true
    }

    /** The child pulled the notification panel over a call, or over the dialer that was opened from here. */
    private fun dialerBehindPanel(snapshot: WindowSnapshot): Boolean {
        if (LockEnforcementPolicy.isOnlyPanelInSight(snapshot)) {
            val inCall = runCatching {
                getSystemService(android.telecom.TelecomManager::class.java)?.isInCall == true
            }.getOrDefault(false)
            if (inCall || calls.isRinging() || shadeAudioModeNormal() == false) return true
        }
        val opening = com.familyshield.agent.commands.LockActivity.dialerOpening
        val sinceOpenedMs = opening.sinceOpenedMs(SystemClock.elapsedRealtime()) ?: return false
        val resumed = lastResumedApp(sinceOpenedMs)
        // Android reports with a delay. An older report about our own screen says nothing once the dialer was seen after it.
        val lastResumed = resumed?.first?.takeUnless { it == packageName && opening.seenSince(resumed.second) }
        val lastReported = LockEnforcementPolicy.lastReportedApp(lastSeenMsByPkg, packageName, opening.tappedUptimeMs)
        val behind = LockEnforcementPolicy.isDialerBehindPanel(snapshot, packageName, packageFacts, lastResumed, lastReported)
        if (!behind && lastResumed != null) opening.left()
        // A call was asked about first. Without one the open panel is no place to stay: Lock comes up, with its emergency call.
        if (behind && snapshot.activePackage == "com.android.systemui") {
            return opening.mayStayUnderPanel(SystemClock.elapsedRealtime())
        }
        return behind
    }

    /** The app whose screen Android opened last in this time and when (monotonic clock), or null when Android does not say. */
    private fun lastResumedApp(withinMs: Long): Pair<String, Long>? = runCatching {
        val now = System.currentTimeMillis()
        val elapsed = SystemClock.elapsedRealtime()
        val events = getSystemService(android.app.usage.UsageStatsManager::class.java)?.queryEvents(now - withinMs, now + 1_000L)
        val event = android.app.usage.UsageEvents.Event()
        var last: Pair<String, Long>? = null
        while (events?.getNextEvent(event) == true) {
            if (event.eventType == com.familyshield.agent.security.UnboundTamperPolicy.EVENT_ACTIVITY_RESUMED) {
                last = event.packageName to elapsed - (now - event.timeStamp)
            }
        }
        last
    }.getOrNull()

    /** When the windows were last read. */
    private var snapshotAtMs = 0L

    /** When each app last reported something, or was read in front without the cache. */
    private val lastSeenMsByPkg = HashMap<String, Long>()

    /**
     * Home or another app is in front of an SOS that has nothing pending, on a phone that is on and unlocked. Another app
     * counts during a countdown too: the countdown and its alert go on, but they keep none of our screens away from the app.
     */
    private fun childLeftSos(snapshot: WindowSnapshot): Boolean =
        (SosActivity.canBeLeft &&
            LockEnforcementPolicy.isSosLeftFor(snapshot, packageName, packageFacts, SosActivity.pausedAtMs) { lastSeenMsByPkg[it] } ||
            SosActivity.canBeLeftForAnotherApp &&
            anotherAppOverSos(snapshot)) &&
            getSystemService(android.os.PowerManager::class.java)?.isInteractive == true &&
            getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked == false

    /** Or the home screen that we sent ourselves to make room for the block screen of such an app. */
    private fun anotherAppOverSos(snapshot: WindowSnapshot): Boolean {
        val pausedAt = SosActivity.pausedAtMs
        val ourHome = blockRaisePolicy.pendingRaise() != null || raiseToCheck != null
        return LockEnforcementPolicy.isAnotherAppOverSos(snapshot, packageName, packageFacts, pausedAt) { lastSeenMsByPkg[it] } ||
            ourHome && LockEnforcementPolicy.isSosLeftFor(snapshot, packageName, packageFacts, pausedAt) { lastSeenMsByPkg[it] }
    }

    private val leftLock = OwnPages.LeftLock()

    private val leftLockLook = Runnable {
        // isRunning belongs to the process: a service that was unbound must not act for the next one.
        if (!isRunning || activeInstance !== this) return@Runnable
        val snapshot = windowSnapshot()
        val lockShowing = com.familyshield.agent.commands.LockActivity.isShowing
        if (OwnPages.LeftLock.lockComesBack(snapshot.activePackage, packageName, lastClassByPkg[packageName], lockShowing)) {
            enforceLockState(snapshot, packageName, ownPageUnknown = true)
        }
    }

    private fun cancelLeftLockLook() {
        main.removeCallbacks(leftLockLook)
        leftLock.forget()
    }

    /** [ownPageUnknown] = the page of ours in front isn't Lock's, whatever its last name was. */
    private fun enforceLockState(snapshot: WindowSnapshot, fallbackPackage: String?, ownPageUnknown: Boolean = false) {
        val mode = effectiveLockMode()
        if (!LockEnforcementPolicy.isLockingMode(mode)) {
            clearLockBackstop()
            return
        }
        // osra-security#95: never launch LockActivity while the system keyguard is still locked
        // (LockActivity defers to keyguard per #87, so launching over keyguard/AOD only burns lockRetryBudget).
        if (getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked == true) return
        if (waitsForDialer(snapshot)) return
        // Issue #1183: parent-configured always-allowed apps stay usable while locked, while any
        // non-allowed app (alone or alongside an allowed app in split-screen/PiP) still raises lock.
        val alwaysAllowed = rules.cachedRules()?.alwaysAllowedApps?.toSet().orEmpty()
        val ownWindowClass = resolveOwnLockWindowClass().takeUnless { ownPageUnknown } ?: LockEnforcementPolicy.UNKNOWN_OWN_WINDOW_CLASS.takeIf { ownPageUnknown }
        val leftSos = childLeftSos(snapshot)
        val protectedOwnScreenShowing = GuardGateState.showing || SosActivity.isOpenOrOpening && !leftSos
        var shouldRaise = LockEnforcementPolicy.shouldReraise(
            mode,
            snapshot,
            packageName,
            packageFacts,
            alwaysAllowed,
            ownWindowClass,
            protectedOwnScreenShowing,
        )
        // No window list from the OS (some OEMs): keep the #165 behaviour and decide from the
        // package resolved for the event, which is a hint but better than no re-raise at all.
        if (!shouldRaise && snapshot.windows.isEmpty() && snapshot.activePackage.isNullOrBlank()) {
            shouldRaise = LockEnforcementPolicy.shouldReraise(
                mode,
                fallbackPackage,
                packageName,
                packageFacts,
                alwaysAllowed,
                ownWindowClass,
                protectedOwnScreenShowing,
            )
        }
        if (!shouldRaise) {
            clearLockBackstop()
            return
        }
        val now = System.currentTimeMillis()
        if (now - lastReraiseMs < LockEnforcementPolicy.RERAISE_DEBOUNCE_MS) return
        val signature = snapshot.signature.ifEmpty { "fallback:${fallbackPackage.orEmpty()}" }
        val retryDecision = allowOverlay(lockRetryBudget, signature, snapshot.layout, "lock")
        val backstop = com.familyshield.agent.setup.MiuiLaunchBackstopPolicy.decide(
            enabled = com.familyshield.agent.ui.theme.ChildUxFlags.miuiLockBackstopEnabled,
            manufacturer = android.os.Build.MANUFACTURER,
            retryDecision = retryDecision,
        )
        if (retryDecision != RetryDecision.ATTEMPT) {
            applyMiuiBackstop(
                cover = lockBackstopCover,
                surface = com.familyshield.agent.setup.MiuiBackstopSurface.LOCK,
                decision = backstop,
            )
            return
        }
        // Asked again right before the start: the child can have come back to SOS. The windows are only read again when
        // the first reading is old, because an app that is still starting can keep us waiting for half a second.
        val current = if (SystemClock.uptimeMillis() - snapshotAtMs > SNAPSHOT_AGE_MS) windowSnapshot() else snapshot
        if (leftSos && SosActivity.isOpenOrOpening && !childLeftSos(current)) {
            clearLockBackstop()
            return
        }
        lockBackstopCover.remove()
        lastReraiseMs = now
        Log.i(TAG, "Lock starts, event: ${LockEnforcementPolicy.describe(snapshot, packageName, packageFacts)}, own window known: ${ownWindowClass in LockEnforcementPolicy.LOCK_EXEMPT_OWN_CLASSES}")
        startActivity(
            Intent(this, com.familyshield.agent.commands.LockActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                .putExtra(com.familyshield.agent.commands.LockActivity.EXTRA_MODE, mode)
                .apply {
                    val left = SosActivity.pausedAtMs
                    if (leftSos && left != null) putExtra(com.familyshield.agent.commands.LockActivity.EXTRA_SOS_LEFT_AT_MS, left)
                },
        )
    }

    private fun clearLockBackstop() {
        lockBackstopCover.remove()
        lockRetryBudget.reset()
    }

    private fun clearBlockBackstop() {
        blockBackstopCover.remove()
        blockBackstopActive = false
    }

    private fun clearGuardBackstop() {
        guardBackstopCover.remove()
        guardRetryBudget.reset()
    }

    private fun removeAllMiuiBackstopCovers() {
        clearLockBackstop()
        clearBlockBackstop()
        clearGuardBackstop()
    }

    private fun fullScreenBackstopBounds(): WindowBounds? {
        val dm = resources.displayMetrics
        return com.familyshield.agent.setup.MiuiLaunchBackstopPolicy.fullScreenBounds(dm.widthPixels, dm.heightPixels)
    }

    private fun applyMiuiBackstop(
        cover: PipCoverOverlay,
        surface: com.familyshield.agent.setup.MiuiBackstopSurface,
        decision: com.familyshield.agent.setup.MiuiBackstopDecision,
    ) {
        if (!decision.showAccessibilityCover) {
            cover.remove()
            return
        }
        val bounds = fullScreenBackstopBounds()
        if (bounds != null) {
            cover.update(bounds)
        }
        if (decision.alertParent) {
            Log.w(TAG, "MIUI backstop: ${surface.wire} launch aborted; raised accessibility cover (#1236)")
            TamperAlertWorker.enqueue(
                this,
                TamperAlertWorker.TYPE_MIUI_LAUNCH_BLOCKED,
                detail = com.familyshield.agent.setup.MiuiLaunchBackstopPolicy.ALERT_BODY,
                eventAtMs = System.currentTimeMillis(),
                app = surface.wire,
            )
        }
    }

    private fun collectTexts(node: AccessibilityNodeInfo, out: MutableList<CharSequence?>, depth: Int) {
        if (depth > 12 || out.size > 200) return
        node.text?.let { out.add(it) }
        node.contentDescription?.let { out.add(it) }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            try {
                collectTexts(child, out, depth + 1)
            } finally {
                runCatching { child.recycle() }
            }
        }
    }

    private fun collapseShadeAfterRingEnded() {
        collapseShadeOnRingClosed(
            isRunning = isRunning,
            locked = isEffectiveLockActive(),
            lastSystemUiClass = lastClassByPkg[ShadePolicy.SHADE_PACKAGE],
            apiLevel = Build.VERSION.SDK_INT,
            callRinging = calls.isRinging(),
        ) {
            val dismissed = performGlobalAction(GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE)
            val e06Gen = if (BuildConfig.DEBUG) e06TraceBuffer.currentGeneration() else 0L
            if (e06Gen != 0L) {
                recordE06DismissPostCall(
                    generation = e06Gen,
                    slot = E06ShadeDiagnostics.TraceSlot.TRIGGER_RING_END,
                    locked = isEffectiveLockActive(),
                    ringing = calls.isRinging(),
                    dismissed = dismissed,
                )
            }
            noteShade("trigger")
            if (shadeFollowUp == null) shadeFollowUps = 0
            scheduleShadeRecheck(delayMs = SHADE_RECHECK_MS, slot = ShadePulse.STATE)
            scheduleShadeRecheck(delayMs = SHADE_LATE_RECHECK_MS, slot = ShadePulse.LATE)
            // #741 AL01: on a loaded device SystemUI can still be settling the shade after 700 ms, and no
            // further event arrives, so the shade stayed over Lock. Two bounded tail pulses, no loop; each
            // does nothing once Lock has ended (ShadePolicy.shouldRecheck).
            scheduleShadeRecheck(delayMs = SHADE_TAIL_RECHECK_MS, slot = ShadePulse.TAIL)
            scheduleShadeRecheck(delayMs = SHADE_FINAL_RECHECK_MS, slot = ShadePulse.FINAL)
        }
    }

    override fun onInterrupt() = Unit

    private fun showPageBlockedToast() {
        main.post {
            runCatching {
                android.widget.Toast.makeText(this, com.familyshield.agent.R.string.site_page_blocked, android.widget.Toast.LENGTH_SHORT).show()
            }
        }
    }

    companion object {
        private const val SOS_RECHECK_MS = 500L
        private const val DIALER_CHECK_MS = 250L
        private const val SOS_LEFT_CHECK_MS = 100L
        private const val SOS_LEFT_LOOK_MS = 3_000L
        private const val SNAPSHOT_AGE_MS = 100L
        private const val TAG = "AccessibilityMonitor"

        /** osra-security#186: our own Home and raise decisions, read by the emulator tests on failure. */
        private const val BLOCK_TRACE_TAG = "OsraBlockTrace"

        internal const val SHADE_RECHECK_MS = 250L
        internal const val SHADE_LATE_RECHECK_MS = 700L
        internal const val SHADE_TAIL_RECHECK_MS = 1_200L
        internal const val SHADE_FINAL_RECHECK_MS = 2_000L
        internal const val SHADE_FOLLOWUP_MS = 1_000L
        private const val SHADE_TRACE_MAX = 24
        internal const val SHADE_CONTENT_RECHECK_MS = 300L

        internal fun isNonEssentialBlocked(isEssential: Boolean, lockedOrRuleBlocked: Boolean): Boolean =
            !isEssential && lockedOrRuleBlocked

        internal fun bindRingWindowCallbacks(
            scheduler: IncomingRingWindow.Scheduler,
            onClosed: () -> Unit,
        ) {
            IncomingRingWindow.bindCallbacks(onClosed = onClosed, expiryScheduler = scheduler)
        }

        internal fun collapseShadeOnRingClosed(
            isRunning: Boolean,
            locked: Boolean,
            lastSystemUiClass: String?,
            apiLevel: Int,
            callRinging: Boolean,
            onCollapse: () -> Unit,
        ) {
            if (!isRunning) return
            if (ShadePolicy.shouldCollapse(
                    locked = locked,
                    packageName = ShadePolicy.SHADE_PACKAGE,
                    className = lastSystemUiClass,
                    apiLevel = apiLevel,
                    callRinging = callRinging,
                )
            ) {
                onCollapse()
            }
        }

        /**
         * Issue #231 review: true while the system holds this service bound, set from
         * [onServiceConnected] and cleared when it unbinds. `EnforceabilityPolicy` uses it for the
         * `lock`/`pause` accessibility path: the bound service is exempt from the background-activity
         * launch rule and re-raises the overlay, whereas `Settings.Secure` only says the user enabled
         * it. Same-process state, so it describes the process that is about to dispatch the command.
         */
        private val _runningState = MutableStateFlow(false)

        /**
         * Live state of [isRunning] so foreground onboarding screens waiting for the OS to finish
         * binding after the parent returns from Settings advance immediately (#1131 review).
         */
        val runningState: StateFlow<Boolean> = _runningState.asStateFlow()

        var isRunning: Boolean
            get() = _runningState.value
            internal set(value) {
                _runningState.value = value
            }

        @Volatile
        private var activeInstance: AccessibilityMonitorService? = null

        /**
         * Issue #1183 after-test follow-up: pauses active non-always-allowed media sessions when
         * device Lock activates while [com.familyshield.agent.enforcement.LockForceCloseFlags.enabled] is true.
         */
        /** #741 AL01 E06: the last shade decisions, for the emulator test's failure message only. */
        internal fun shadeTraceForTest(): String =
            activeInstance?.shadeTraceSnapshot ?: "service not bound"

        /** SOS was tapped or its countdown started: look again when that no longer holds our screens back. */
        internal fun checkAfterSosHold() {
            val service = activeInstance ?: return
            service.main.removeCallbacks(service.sosHoldOver)
            service.main.postDelayed(service.sosHoldOver, com.familyshield.agent.sos.SosOpening.OPEN_LIMIT_MS)
        }

        /** SOS is no longer in front, on the main thread. */
        internal fun checkSosLeft() {
            val service = activeInstance ?: return
            service.main.removeCallbacks(service.sosLeftCheck)
            service.main.postDelayed(service.sosLeftCheck, SOS_LEFT_CHECK_MS)
        }

        /** SOS was tapped: look whether its screen came up. A new tap starts the time again. */
        internal fun checkSosSoon() {
            val service = activeInstance ?: return
            service.main.removeCallbacks(service.sosOpenedCheck)
            service.main.postDelayed(service.sosOpenedCheck, com.familyshield.agent.sos.SosOpening.REOPEN_AFTER_MS)
        }

        /** Background recovery hands a lock in force to the running service, which knows what is in front. */
        internal fun requestLockCheck() {
            val service = activeInstance ?: return
            service.main.post { service.onUserPresentLockCheck() }
        }

        /**
         * #741 AL01 E06 / osra-security#161: debug-only opt-in structured trace lifecycle for E06.
         * No-op in release builds ([BuildConfig.DEBUG] == false).
         */
        internal fun enableE06TraceForTest() {
            if (!BuildConfig.DEBUG) return
            activeInstance?.let { svc ->
                svc.e06HomeSentAtElapsedMs = 0L
                svc.e06LauncherSeenAtElapsedMs = 0L
                svc.e06HomeFallbackCount = 0
                svc.e06ResyncExpandCount = 0
                svc.e06TraceBuffer.enableAndReset(SystemClock.elapsedRealtime())
            }
        }

        internal fun disableAndResetE06TraceForTest() {
            if (!BuildConfig.DEBUG) return
            activeInstance?.let { svc ->
                svc.e06HomeSentAtElapsedMs = 0L
                svc.e06LauncherSeenAtElapsedMs = 0L
                svc.e06HomeFallbackCount = 0
                svc.e06ResyncExpandCount = 0
                svc.e06TraceBuffer.disableAndReset()
            }
        }

        internal fun e06HomeFallbackCountForTest(): Int =
            if (!BuildConfig.DEBUG) 0 else activeInstance?.e06HomeFallbackCount ?: 0

        internal fun e06ResyncExpandCountForTest(): Int =
            if (!BuildConfig.DEBUG) 0 else activeInstance?.e06ResyncExpandCount ?: 0

        internal fun e06TraceSnapshotForTest(): E06ShadeDiagnostics.TraceSnapshot? =
            if (!BuildConfig.DEBUG) null else activeInstance?.e06TraceBuffer?.snapshot()

        internal fun e06HomeSentAtElapsedMsForTest(): Long =
            if (!BuildConfig.DEBUG) 0L else activeInstance?.e06HomeSentAtElapsedMs ?: 0L

        internal fun e06LauncherSeenAtElapsedMsForTest(): Long =
            if (!BuildConfig.DEBUG) 0L else activeInstance?.e06LauncherSeenAtElapsedMs ?: 0L

        internal fun recordE06LockFocusRegainedForTest(nowElapsedMs: Long) {
            if (!BuildConfig.DEBUG) return
            val svc = activeInstance ?: return
            val gen = svc.e06TraceBuffer.currentGeneration()
            if (gen == 0L) return
            svc.e06TraceBuffer.recordIfGenerationMatches(
                expectedGeneration = gen,
                nowElapsedMs = nowElapsedMs,
                slot = E06ShadeDiagnostics.TraceSlot.LOCK_FOCUS_REGAINED,
                locked = svc.isEffectiveLockActive(),
                ringing = svc.calls.isRinging(),
                postCallFocusClass = E06ShadeDiagnostics.FocusClass.OWN_APP,
            )
        }

        internal fun onLockActivated() {
            if (!com.familyshield.agent.enforcement.LockForceCloseFlags.enabled) return
            val service = activeInstance ?: return
            service.main.post { service.media.onRulesChanged() }
        }

        /**
         * #1717: synchronously asks the bound accessibility service to cover the screen and clear
         * a matched protected Settings/MIUI page out of its task before sending the phone Home.
         */
        internal fun requestSettingsTaskTeardownOnDismiss(): Boolean =
            activeInstance?.startSettingsTaskTeardownOnDismiss() ?: false

        private val bindCount = java.util.concurrent.atomic.AtomicInteger(0)
        @Volatile private var firstBindElapsedMs: Long? = null

        /**
         * Issue #132: [ensureLocationServiceRunning]'s decision, pure so the JVM suite holds it in
         * the `BootStartPolicyTest` style (an [AccessibilityService] cannot be instantiated in a
         * plain JVM test). `null` means there is nothing to start: the service is already running,
         * or the device is not paired and a foreground service would upload nothing.
         */
        internal fun locationStartDecision(
            isServiceRunning: Boolean,
            paired: Boolean,
            hasFineLocation: Boolean,
            hasCoarseLocation: Boolean,
            hasBackgroundLocation: Boolean,
            apiLevel: Int,
        ): LocationStartPolicy.Decision? = when {
            isServiceRunning -> null
            // Issue #472: the pair state is an input to the shared rule, not a second guard here.
            else -> LocationStartPolicy.decide(
                isPaired = paired,
                hasFineLocation = hasFineLocation,
                hasCoarseLocation = hasCoarseLocation,
                hasBackgroundLocation = hasBackgroundLocation,
                apiLevel = apiLevel,
            )
        }
    }
}
