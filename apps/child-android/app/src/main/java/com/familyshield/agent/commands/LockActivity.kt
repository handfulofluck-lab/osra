package com.familyshield.agent.commands

import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.setContent
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.core.graphics.drawable.toBitmap
import androidx.core.view.WindowCompat
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.network.dto.ParentCallContactDto
import com.familyshield.agent.ui.brand.OsraBedtimePicture
import com.familyshield.agent.ui.brand.OsraBrandBlock
import com.familyshield.agent.ui.brand.OsraButtonIcon
import com.familyshield.agent.ui.brand.OsraEmergencyNoteBox
import com.familyshield.agent.ui.brand.OsraSloganFooter
import com.familyshield.agent.ui.brand.OsraStateBadge
import com.familyshield.agent.ui.callparent.CallParentChooser
import com.familyshield.agent.ui.callparent.CallParentDecision
import com.familyshield.agent.ui.callparent.CallParentNoNumberDialog
import com.familyshield.agent.ui.callparent.CallParentPolicy
import com.familyshield.agent.ui.theme.OsraTheme
import com.familyshield.agent.ui.theme.OsraTokens
import com.familyshield.agent.enforcement.AndroidPackageFacts
import com.familyshield.agent.enforcement.BedtimeLockPolicy
import com.familyshield.agent.enforcement.BlockExplainPolicy
import com.familyshield.agent.enforcement.KeyguardPolicy
import com.familyshield.agent.enforcement.LockEnforcementPolicy
import com.familyshield.agent.enforcement.LockScreenPolicy
import com.familyshield.agent.enforcement.LockPeriodTracker
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.network.DeviceUnlinker
import dagger.hilt.android.EntryPointAccessors
import java.time.ZonedDateTime

/** Launchable always-allowed app shortcut shown on [LockActivity] when the device is locked (#1183, #1305 item 1). */
data class AlwaysAllowedShortcut(
    val packageId: String,
    val label: String,
    val icon: ImageBitmap? = null,
)

/** Pure JVM filter/sorter for always-allowed app buttons displayed under Lock (#1183 + #1240 R3). */
object LockAlwaysAllowedPolicy {
    fun resolveLaunchable(
        alwaysAllowedPackages: Collection<String>,
        ownPackage: String,
        homePackages: Set<String> = emptySet(),
        resolveLabel: (String) -> String?,
    ): List<AlwaysAllowedShortcut> = alwaysAllowedPackages
        .asSequence()
        .map { it.trim() }
        .filter { it.isNotEmpty() && it != ownPackage }
        .filterNot { LockEnforcementPolicy.isLockAllowlistDenied(it, homePackages) }
        .distinct()
        .mapNotNull { pkg ->
            resolveLabel(pkg)?.trim()?.takeIf { it.isNotEmpty() }?.let { AlwaysAllowedShortcut(pkg, it) }
        }
        .sortedBy { it.label.lowercase() }
        .toList()
}

/** Pure JVM route selection for the [LockActivity] emergency-call control (osra-security#95/#97 L4). */
object LockEmergencyDialPolicy {
    /**
     * Public-SDK string action for the OS emergency dialer (matches
     * [com.familyshield.agent.enforcement.AndroidPackageFacts.EmergencyDialerIntent] and
     * `AndroidManifest.xml` `<queries>`). Never uses `@SystemApi` or `ACTION_CALL`.
     */
    const val EMERGENCY_DIALER_ACTION: String = "com.android.phone.EmergencyDialer.DIAL"

    enum class EmergencyRoute { SYSTEM_EMERGENCY_DIALER, DIALER_FALLBACK }

    /**
     * Selects the OS emergency dialer when a handler resolves on this device, falling back to
     * `Intent.ACTION_DIAL` (which never places a call automatically and is exempt in
     * [LockEnforcementPolicy]) when an OEM omits or restricts an `EmergencyDialer.DIAL` handler.
     */
    fun selectEmergencyRoute(hasEmergencyDialerHandler: Boolean): EmergencyRoute =
        if (hasEmergencyDialerHandler) {
            EmergencyRoute.SYSTEM_EMERGENCY_DIALER
        } else {
            EmergencyRoute.DIALER_FALLBACK
        }
}

/**
 * Pure JVM policy deciding whether closing [com.familyshield.agent.sos.SosActivity] must return
 * straight to [LockActivity] so no launcher or third-party app is ever exposed in between.
 */
object LockSosReturnPolicy {
    fun returnModeFor(manualMode: String, bedtimeEffectiveMode: String): String? {
        if (LockEnforcementPolicy.isLockingMode(manualMode) && manualMode != LockActivity.MODE_BEDTIME) {
            return manualMode
        }
        return bedtimeEffectiveMode.takeIf(LockEnforcementPolicy::isLockingMode)
    }
}

/**
 * Full-screen overlay used by CommandDispatcher. MODE_LOCKED shows "device locked by your
 * parent" (fallback when the app is not device owner); MODE_BEDTIME shows the scheduled
 * bedtime lock overlay (#1445); MODE_PAUSED_INTERNET is kept as a LockPeriodTracker label
 * (Feature #11); MODE_UNLOCK requests keyguard dismissal and finishes; MODE_DISMISS just
 * finishes (used by resume_internet to tear down any legacy paused-internet overlay).
 * Single-task: repeat commands re-deliver via onNewIntent and re-apply.
 * Cannot be dismissed with Back or Home (AND-05): back is swallowed and navigation away re-raises.
 *
 * Issue #233 review (F2): the intent is only a wake-up — what is drawn comes from [LockState],
 * through [LockScreenPolicy], so a replayed MODE_UNLOCK cannot finish a lock a later `lock` raised.
 */
class LockActivity : ComponentActivity() {

    private val allowedAppsState = mutableStateOf<List<AlwaysAllowedShortcut>>(emptyList())
    private val backAtState = mutableStateOf<String?>(null)
    private val callParentChoices = mutableStateOf<List<ParentCallContactDto>>(emptyList())
    private val showNoParentNumberDialog = mutableStateOf(false)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        @Suppress("DEPRECATION")
        // Issue #87: FLAG_SHOW_WHEN_LOCKED is deliberately NOT set. Drawing over the keyguard put this
        // activity in front of the bouncer and locked the owner out of their own PIN (2026-10-17, handset).
        // The overlay defers to the keyguard instead — see applyMode and KeyguardPolicy.
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                // Intercept and swallow back press: lock/pause overlay cannot be dismissed by child (AND-05)
            }
        })
        // Finished before it has a window, so SOS below it stays what the child sees.
        if (sosIsBack(intent)) {
            finish()
            return
        }
        applyMode(intent)
    }

    /** SOS comes first: the child was back in it before this start reached us. The service raises Lock when SOS is left again. */
    private fun sosIsBack(intent: Intent): Boolean {
        val leftAt = intent.getLongExtra(EXTRA_SOS_LEFT_AT_MS, -1L)
        return leftAt >= 0 && com.familyshield.agent.sos.SosActivity.isBackSince(leftAt)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (sosIsBack(intent)) {
            com.familyshield.agent.sos.SosActivity.noteOpening()
            startActivity(
                Intent(this, com.familyshield.agent.sos.SosActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(com.familyshield.agent.sos.SosActivity.EXTRA_REOPEN, true),
            )
        }
        applyMode(intent)
    }

    /**
     * Issue #488: an overlay left open across an unlink kept saying the device was locked. The unlink
     * clears [LockState] before it announces itself, so the receiver re-reads it rather than trusting the
     * broadcast. The background path needs nothing new: [onResume] already finishes when [LockState]
     * no longer holds a locking mode.
     */
    private fun currentEffectiveMode(): String {
        val manual = LockState.mode(this)
        if (LockEnforcementPolicy.isLockingMode(manual) && manual != MODE_BEDTIME) return manual
        return runCatching {
            val ep = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
            com.familyshield.agent.enforcement.BedtimeLockOverrideStore.resolveEffectiveMode(
                context = this,
                rules = ep.ruleRepository(),
                settings = ep.agentSettings(),
                consent = ep.consentState(),
            )
        }.getOrDefault(manual)
    }

    private val unlinkedReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != DeviceUnlinker.ACTION_UNLINKED) return
            if (!LockState.isActive(this@LockActivity)) finish()
        }
    }

    override fun onStart() {
        super.onStart()
        // #830: every raise of the overlay is one attempt in the open lock period. The unlock intent
        // clears LockState first, so dismissing the overlay is not counted.
        if (LockState.isActive(this)) LockPeriodTracker.attempt(this)
        ContextCompat.registerReceiver(
            this,
            unlinkedReceiver,
            IntentFilter(DeviceUnlinker.ACTION_UNLINKED),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        // Issue #233 review (F1): our own visible window is what lets Android start this activity
        // from the background (BAL_ALLOW_VISIBLE_WINDOW), so CommandDispatcher checks this flag
        // before launching an unlock. Cleared in onStop: an activity that is no longer visible is
        // nothing an unlock can take down, and a blind launch would only recreate the blocked
        // activity record F2 describes.
        onStartedVisible()
        emergencyDialerOpenedAtMs = null
    }

    override fun onStop() {
        runCatching { unregisterReceiver(unlinkedReceiver) }
        super.onStop()
        onStoppedVisible()
    }

    override fun onResume() {
        super.onResume()
        // Issue #233 review (F2) / #1445: an instance restored from Recents may still be drawing a
        // mode the parent already cleared or a bedtime window that ended. The effective lock mode
        // (manual LockState or active scheduled bedtime) is the truth.
        val decision = LockScreenPolicy.resolve(currentEffectiveMode(), intent.getStringExtra(EXTRA_MODE))
        if (decision !is LockScreenPolicy.Decision.Show) finish()
        else {
            allowedAppsState.value = loadAlwaysAllowedShortcuts(decision.mode)
            backAtState.value = bedtimeBackAt(decision.mode)
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // Deliberately does NOT re-raise. See onPause.
    }

    override fun onPause() {
        super.onPause()
        // The overlay is re-raised by AccessibilityMonitorService for every NON-EXEMPT foreground
        // window (LockEnforcementPolicy.shouldReraise, debounced), not by this activity. That split
        // matters: an unconditional self-re-raise here runs on the way out — before the next window
        // is known — so it also ran when the next window was the emergency dialer, and the overlay
        // took the front back after the child had opened it (found on the handset 2026-10-17: with
        // the exemption in place, S1 still read LockActivity on top at 2/6/11 s, and the control run
        // with the overlay down showed the dialer's task had been created but never resumed).
        // Cost of the split: with the accessibility service off there is no self-re-raise, and that
        // service is already a hard requirement for blocking and the tamper guard (status screen:
        // "nothing works without it").
    }

    private fun applyMode(intent: Intent) {
        // Issue #233 review (F2): the intent is a wake-up, LockState is the truth. Drawing from the
        // intent let a replayed MODE_UNLOCK — queued on an activity record a refused `lock` created
        // and never started — finish a lock screen a later `lock` had just raised (measured on the
        // Flip4, 2026-10-20: 5 ms after on_create, with the `lock` ack saying via=overlay).
        when (val decision = LockScreenPolicy.resolve(currentEffectiveMode(), intent.getStringExtra(EXTRA_MODE))) {
            is LockScreenPolicy.Decision.Show -> {
                // Issue #87: never draw over the keyguard. The bouncer must stay reachable so the
                // owner can enter their PIN; LockState keeps the mode and AccessibilityMonitorService
                // re-raises the overlay over the first non-exempt window after the keyguard is gone.
                val keyguardLocked = getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true
                if (KeyguardPolicy.shouldDeferToKeyguard(decision.mode, keyguardLocked)) {
                    finish()
                    return
                }
                allowedAppsState.value = loadAlwaysAllowedShortcuts(decision.mode)
                backAtState.value = bedtimeBackAt(decision.mode)
                setContent {
                    val darkTheme = isSystemInDarkTheme()
                    SideEffect {
                        val controller = WindowCompat.getInsetsController(window, window.decorView)
                        controller.isAppearanceLightStatusBars = !darkTheme
                        controller.isAppearanceLightNavigationBars = !darkTheme
                    }
                    OsraTheme.OsraTheme(darkTheme = darkTheme) {
                        val palette = OsraTheme.LocalOsraPalette.current
                        Surface(
                            modifier = Modifier.fillMaxSize(),
                            color = palette.page,
                            contentColor = palette.ink,
                        ) {
                            Box {
                                OverlayScreen(
                                    mode = decision.mode,
                                    backAt = backAtState.value,
                                    alwaysAllowedApps = allowedAppsState.value,
                                    onOpenAllowedApp = ::openAllowedApp,
                                    onEmergencyCall = ::openEmergencyDialer,
                                    onCallParent = ::openCallParent,
                                    onSendSos = ::openSos,
                                )
                                // #1394 review (Claude, 7319905824): the parent button uses the same
                                // policy and chooser as BlockActivity. One parent is dialled directly;
                                // two or more open the chooser instead of guessing.
                                if (callParentChoices.value.isNotEmpty()) {
                                    CallParentChooser(
                                        title = stringResource(R.string.c02_call_parent),
                                        closeLabel = stringResource(R.string.c02_rules_close),
                                        contacts = callParentChoices.value,
                                        onDismiss = { callParentChoices.value = emptyList() },
                                        onContactSelected = { contact ->
                                            callParentChoices.value = emptyList()
                                            openParentDialer(contact.phoneE164)
                                        },
                                    )
                                }
                                if (showNoParentNumberDialog.value) {
                                    CallParentNoNumberDialog(
                                        title = stringResource(R.string.call_parent_no_number_title),
                                        body = stringResource(R.string.call_parent_no_number_body),
                                        closeLabel = stringResource(R.string.c02_rules_close),
                                        onDismiss = { showNoParentNumberDialog.value = false },
                                    )
                                }
                            }
                        }
                    }
                }
            }
            // Stored state says nothing of ours is up. The intent only decides whether the keyguard
            // our own lockNow() may have raised is dismissed on the way out.
            LockScreenPolicy.Decision.DismissKeyguard -> {
                getSystemService(KeyguardManager::class.java)?.requestDismissKeyguard(this, null)
                finish()
            }
            LockScreenPolicy.Decision.Finish -> finish()
        }
    }

    private fun loadAlwaysAllowedShortcuts(mode: String): List<AlwaysAllowedShortcut> {
        if (!LockEnforcementPolicy.isLockingMode(mode)) return emptyList()
        val packages = runCatching {
            EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
                .ruleRepository()
                .cachedRules()
                ?.alwaysAllowedApps
                .orEmpty()
        }.getOrDefault(emptyList())
        val homePackages = runCatching { AndroidPackageFacts(applicationContext).homePackages() }
            .getOrDefault(emptySet())
        return LockAlwaysAllowedPolicy.resolveLaunchable(
            alwaysAllowedPackages = packages,
            ownPackage = packageName,
            homePackages = homePackages,
            resolveLabel = { pkg ->
                if (packageManager.getLaunchIntentForPackage(pkg) == null) {
                    null
                } else {
                    runCatching {
                        packageManager.getApplicationLabel(packageManager.getApplicationInfo(pkg, 0)).toString()
                    }.getOrNull()
                }
            },
        ).map { shortcut ->
            shortcut.copy(icon = loadAppIcon(shortcut.packageId))
        }
    }

    /** "Back at 07:00" or "Back tomorrow at 07:00" for bedtime (some languages name the device); null for a parent's lock. */
    private fun bedtimeBackAt(mode: String): String? {
        if (mode != MODE_BEDTIME) return null
        // A lock screen without the time is fine; a lock screen that fails to open is not.
        return runCatching {
            val rules = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
                .ruleRepository()
                .cachedRules()
            BedtimeLockPolicy.activeWindowEnd(rules, ZonedDateTime.now())?.let { end ->
                val text = if (end.isTomorrow) R.string.lock_bedtime_back_at_tomorrow else R.string.lock_bedtime_back_at_today
                getString(text, BlockExplainPolicy.ltrIsolate(end.hhMm))
            }
        }.getOrNull()
    }

    private fun loadAppIcon(packageId: String): ImageBitmap? = runCatching {
        packageManager.getApplicationIcon(packageId)
            .toBitmap(APP_ICON_PX, APP_ICON_PX, Bitmap.Config.ARGB_8888)
            .asImageBitmap()
    }.getOrNull()

    private fun openAllowedApp(packageId: String) {
        if (allowedAppsState.value.none { it.packageId == packageId }) return
        val launch = packageManager.getLaunchIntentForPackage(packageId) ?: return
        launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        runCatching { startActivity(launch) }
    }

    private fun openEmergencyDialer() {
        dialerOpening.tapped(android.os.SystemClock.elapsedRealtime(), android.os.SystemClock.uptimeMillis())
        emergencyDialerOpenedAtMs = android.os.SystemClock.elapsedRealtime()
        val emergencyIntent = Intent(LockEmergencyDialPolicy.EMERGENCY_DIALER_ACTION)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val hasHandler = runCatching {
            packageManager.resolveActivity(emergencyIntent, 0) != null
        }.getOrDefault(false)
        if (LockEmergencyDialPolicy.selectEmergencyRoute(hasHandler) ==
            LockEmergencyDialPolicy.EmergencyRoute.SYSTEM_EMERGENCY_DIALER &&
            runCatching { startActivity(emergencyIntent) }.isSuccess
        ) {
            return
        }
        openDialer()
    }

    /**
     * #1394 review (Claude, 7319905824): only the "Call a parent" button moves onto the shared policy.
     * One parent is dialled directly; several open [CallParentChooser], as BlockActivity does. The
     * emergency control keeps [openEmergencyDialer] and is not routed through this at all.
     */
    private fun openCallParent() {
        val rules = EntryPointAccessors.fromApplication(
            applicationContext,
            WorkerEntryPoint::class.java,
        ).ruleRepository()
        when (val decision = CallParentPolicy.decide(rules.cachedRules()?.parentCall?.contacts.orEmpty())) {
            is CallParentDecision.NoNumber -> showNoParentNumberDialog.value = true
            is CallParentDecision.Dial -> openParentDialer(decision.phoneE164)
            is CallParentDecision.Choose -> callParentChoices.value = decision.contacts
        }
    }

    private fun openDialer() {
        runCatching {
            startActivity(Intent(Intent.ACTION_DIAL).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }

    /** The parent number, when the policy picked one; the emergency path keeps [openDialer] untouched. */
    private fun openParentDialer(phoneE164: String?) {
        dialerOpening.tapped(android.os.SystemClock.elapsedRealtime(), android.os.SystemClock.uptimeMillis())
        runCatching {
            startActivity(Intent(Intent.ACTION_DIAL).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                phoneE164?.let { data = Uri.parse(CallParentPolicy.dialUri(it)) }
            })
        }
    }

    /** Opens OSRA's full-screen SOS screen directly from Lock (#1854 keeps SOS on top of Lock). */
    private fun openSos() {
        com.familyshield.agent.sos.SosActivity.noteOpening()
        runCatching {
            startActivity(
                Intent(this, com.familyshield.agent.sos.SosActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }
    }

    companion object {
        private const val APP_ICON_PX: Int = 96

        /** Intent extra selecting the mode (MODE_LOCKED, MODE_BEDTIME, MODE_PAUSED_INTERNET, MODE_UNLOCK or MODE_DISMISS). */
        const val EXTRA_MODE: String = "mode"

        /** When the child had left SOS, for a start that relies on it. */
        internal const val EXTRA_SOS_LEFT_AT_MS: String = "sosLeftAtMs"

        /** Shows the lock overlay. */
        const val MODE_LOCKED: String = "locked"

        /** Shows the scheduled bedtime lock overlay (#1445). */
        const val MODE_BEDTIME: String = com.familyshield.agent.enforcement.BedtimeLockPolicy.MODE_BEDTIME

        /** Mode label recorded in LockPeriodTracker for pause-internet (Feature #11). */
        const val MODE_PAUSED_INTERNET: String = "paused_internet"

        /** Dismisses the keyguard and finishes. */
        const val MODE_UNLOCK: String = "unlock"

        /** Finishes the visible overlay without touching the keyguard (resume_internet). */
        const val MODE_DISMISS: String = "dismiss"

        /**
         * Counts visible instances, and derives [isShowing] from it (issue #241).
         *
         * A single boolean was wrong: if a visible instance finishes and a new one starts before the
         * old one's `onStop`, the old `onStop` clears the flag while the new screen is up — a later
         * `unlock` would then ack `not_showing` and leave that screen in place. The count cannot be
         * misread that way.
         *
         * Process-scoped on purpose: it survives a configuration change (the instance stays started)
         * and resets on process death, which is the right default — after a restart nothing of ours
         * is on screen until a command or the accessibility service raises it again.
         */
        private val visible = VisibleScreens()

        /** True while at least one instance of this activity is visible. */
        val isShowing: Boolean
            get() = visible.isShowing

        /** When Lock opened the emergency dialer, on the monotonic clock; `null` once Lock is back in front. */
        @Volatile
        internal var emergencyDialerOpenedAtMs: Long? = null

        /** Not ended by Lock becoming visible: Lock can flicker while the dialer is still opening. */
        internal val dialerOpening = DialerOpening()

        internal fun onStartedVisible() = visible.started()

        internal fun onStoppedVisible() = visible.stopped()
    }
}

@Composable
private fun OverlayScreen(
    mode: String,
    backAt: String? = null,
    alwaysAllowedApps: List<AlwaysAllowedShortcut> = emptyList(),
    onOpenAllowedApp: (String) -> Unit = {},
    onEmergencyCall: () -> Unit = {},
    onCallParent: () -> Unit = {},
    onSendSos: () -> Unit = {},
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val spaces = OsraTokens.spaces
    val controlShape = RoundedCornerShape(radii.control)
    val stateIcon = if (mode == LockActivity.MODE_PAUSED_INTERNET) {
        R.drawable.ic_state_internet_paused_24
    } else {
        R.drawable.ic_state_lock_24
    }
    val title = when (mode) {
        LockActivity.MODE_BEDTIME -> R.string.c02_reason_bedtime
        LockActivity.MODE_PAUSED_INTERNET -> R.string.lock_paused_internet_title
        else -> R.string.lock_locked_title
    }
    val subtitle = when (mode) {
        LockActivity.MODE_BEDTIME -> R.string.c02_subtitle_bedtime
        LockActivity.MODE_PAUSED_INTERNET -> R.string.lock_paused_internet_body
        else -> R.string.lock_locked_body
    }
    // #489: at targetSdk 35 the screen is drawn edge to edge, so in landscape the title sat under the
    // status bar and the cutout. The root keeps its 32 dp and adds whatever the system bars take.
    // #829 (U30): OsraTheme ground, top brand block, state badge, calm non-red call controls,
    // tint emergency note box, and hairline + slogan + plain non-clickable osratech.com footer.
    BoxWithConstraints(
        modifier = Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing).padding(32.dp),
    ) {
        val viewportHeight = maxHeight
        // A 92 dp tile breaks "Calculator" inside the word from about 130 % text, so the apps become a list there.
        val appsAsList = LocalDensity.current.fontScale >= 1.3f || maxWidth < 292.dp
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
                    .padding(top = spaces.md, bottom = spaces.xl),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                if (mode == LockActivity.MODE_BEDTIME) {
                    OsraBedtimePicture()
                } else {
                    OsraStateBadge(iconRes = stateIcon)
                }
                // The larger picture (72 dp, 56 before) is paid for by the space around it, so Emergency call,
                // Call a parent and SOS stay exactly where they were.
                Spacer(modifier = Modifier.height(spaces.md))
                Text(
                    text = stringResource(title),
                    style = MaterialTheme.typography.headlineMedium.copy(
                        textDirection = TextDirection.Unspecified,
                    ),
                    color = palette.ink,
                    textAlign = TextAlign.Center,
                )
                Spacer(modifier = Modifier.height(spaces.sm))
                Text(
                    text = backAt ?: stringResource(subtitle),
                    style = (if (backAt != null) MaterialTheme.typography.titleMedium else MaterialTheme.typography.bodyMedium)
                        .copy(textDirection = TextDirection.Unspecified),
                    color = if (backAt != null) palette.primary else palette.muted,
                    textAlign = TextAlign.Center,
                )
                if (alwaysAllowedApps.isNotEmpty()) {
                    Spacer(modifier = Modifier.height(spaces.xl))
                    Text(
                        text = stringResource(R.string.lock_always_allowed_heading),
                        style = MaterialTheme.typography.titleSmall.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        color = palette.muted,
                        textAlign = TextAlign.Center,
                    )
                    Spacer(modifier = Modifier.height(spaces.md))
                    alwaysAllowedApps.chunked(if (appsAsList) 1 else 3).forEach { rowApps ->
                        Row(
                            modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
                            horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterHorizontally),
                        ) {
                            rowApps.forEach { app ->
                                AllowedAppIconTile(
                                    app = app,
                                    asRow = appsAsList,
                                    onClick = { onOpenAllowedApp(app.packageId) },
                                )
                            }
                        }
                    }
        }
                // osra-security#95/#97 L4: emergency calling and calling a parent stay directly reachable
                // under Lock/Pause even when the parent has configured no always-allowed apps.
                // #829 (U30): no red on lock screens — a lock is not a danger.
                Spacer(modifier = Modifier.height(spaces.xl))
                OutlinedButton(
                    onClick = onEmergencyCall,
                    modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(vertical = 4.dp),
                    shape = controlShape,
                    border = BorderStroke(1.dp, palette.border),
                    colors = ButtonDefaults.outlinedButtonColors(
                        containerColor = palette.card,
                        contentColor = palette.ink,
                    ),
                ) {
                    OsraButtonIcon(R.drawable.ic_kids_emergency_call_24)
                    Text(
                        text = stringResource(R.string.lock_emergency_call),
                        style = MaterialTheme.typography.labelLarge.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        textAlign = TextAlign.Center,
                    )
                }
                OutlinedButton(
                    onClick = onCallParent,
                    modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(vertical = 4.dp),
                    shape = controlShape,
                    border = BorderStroke(1.dp, palette.border),
                    colors = ButtonDefaults.outlinedButtonColors(
                        containerColor = palette.raised,
                        contentColor = palette.ink,
                    ),
                ) {
                    OsraButtonIcon(R.drawable.ic_kids_phone_24)
                    Text(
                        text = stringResource(R.string.c02_call_parent),
                        style = MaterialTheme.typography.labelLarge.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
                        textAlign = TextAlign.Center,
                    )
                }
                OutlinedButton(
                    onClick = onSendSos,
                    modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(vertical = 4.dp),
                    shape = controlShape,
                    border = BorderStroke(1.dp, palette.border),
                    colors = ButtonDefaults.outlinedButtonColors(
                        containerColor = palette.raised,
                        contentColor = palette.ink,
                    ),
                ) {
                    OsraButtonIcon(R.drawable.ic_kids_sos_help_24)
                    Text(
                        text = stringResource(R.string.c02_send_sos_row),
                        style = MaterialTheme.typography.labelLarge.copy(
                            textDirection = TextDirection.Unspecified,
                        ),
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

@Composable
private fun AllowedAppIconTile(
    app: AlwaysAllowedShortcut,
    asRow: Boolean,
    onClick: () -> Unit,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val tileShape = RoundedCornerShape(radii.card)
    val tileBorder = BorderStroke(
        1.dp,
        if (palette.cardBorder == OsraTheme.Transparent) palette.border else palette.cardBorder,
    )
    val picture: @Composable () -> Unit = {
        if (app.icon != null) {
            Image(
                bitmap = app.icon,
                contentDescription = null,
                modifier = Modifier.size(48.dp).clip(RoundedCornerShape(radii.control)),
            )
        } else {
            val initial = app.label.trim().firstOrNull()?.uppercaseChar()?.toString() ?: "?"
            Box(
                modifier = Modifier
                    .size(48.dp)
                    .clip(RoundedCornerShape(radii.control))
                    .background(palette.tint),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = initial,
                    style = MaterialTheme.typography.titleMedium,
                    color = palette.primary,
                )
            }
        }
    }
    val name: @Composable (Modifier, TextAlign) -> Unit = { nameModifier, align ->
        Text(
            text = app.label,
            modifier = nameModifier,
            style = MaterialTheme.typography.labelMedium.copy(
                textDirection = TextDirection.Unspecified,
            ),
            color = palette.ink,
            textAlign = align,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
    Surface(
        modifier = (if (asRow) Modifier.fillMaxWidth() else Modifier.width(92.dp).heightIn(min = 92.dp))
            .clip(tileShape)
            .clickable(role = Role.Button, onClick = onClick),
        shape = tileShape,
        color = palette.card,
        border = tileBorder,
    ) {
        if (asRow) {
            Row(
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                picture()
                name(Modifier.weight(1f), TextAlign.Start)
            }
        } else {
            Column(
                modifier = Modifier.padding(horizontal = 8.dp, vertical = 10.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
            ) {
                picture()
                Spacer(modifier = Modifier.height(6.dp))
                name(Modifier, TextAlign.Center)
            }
        }
    }
}
