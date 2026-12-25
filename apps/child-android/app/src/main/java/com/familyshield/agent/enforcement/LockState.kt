package com.familyshield.agent.enforcement

import android.content.Context
import com.familyshield.agent.security.TamperScreenPolicy

/**
 * Persisted "what should be on the screen right now" for the parent's lock / pause commands
 * (plan item 1.3, ADR-0010 §5). Before this the overlay's mode lived only in the activity: a swipe
 * from Recents or a reboot cleared it and the child was back in their apps until the next command.
 * Now the dispatcher records the mode here, the accessibility service re-raises the overlay whenever
 * another window comes to the front, and the boot receiver re-applies it after a restart.
 *
 * A boolean-ish string in plain SharedPreferences — not a secret, and it must be readable from a
 * receiver before any encrypted store is open.
 */
object LockState {
    const val MODE_NONE = "none"
    private const val PREFS = "osra_lock_state"
    private const val KEY_MODE = "mode"
    private const val KEY_SINCE = "since_ms"
    private const val KEY_WAITING = "waiting_lock_ids"
    private const val KEY_WITHDRAWN = "withdrawn_lock_ids"
    private const val KEY_UNLOCK_ISSUED = "newest_unlock_issued_ms"
    private const val MAX_IDS = 20

    fun set(context: Context, mode: String, nowMs: Long = System.currentTimeMillis()) {
        prefs(context).edit().putString(KEY_MODE, mode).putLong(KEY_SINCE, nowMs).apply()
    }

    fun clear(context: Context) {
        prefs(context).edit().putString(KEY_MODE, MODE_NONE).remove(KEY_SINCE).apply()
    }

    /**
     * #1240 (B2): upgrade migration for devices that held pre-#1183 `"paused_internet"` in
     * `osra_lock_state`. Pause is network-only now, so drop the legacy overlay mode without
     * touching an active `"locked"` or `"paused"` lock or the VPN sinkhole.
     *
     * @return true if a legacy `"paused_internet"` overlay state was present and cleared.
     */
    fun clearLegacyPausedOverlay(context: Context): Boolean {
        val raw = prefs(context).getString(KEY_MODE, MODE_NONE)
        if (!LockEnforcementPolicy.isLegacyOverlayMode(raw)) return false
        clear(context)
        return true
    }

    fun mode(context: Context): String {
        val raw = prefs(context).getString(KEY_MODE, MODE_NONE)
        if (LockEnforcementPolicy.isLegacyOverlayMode(raw)) {
            clear(context)
            return MODE_NONE
        }
        return LockEnforcementPolicy.normalizeStoredMode(raw)
    }

    fun isActive(context: Context): Boolean = LockEnforcementPolicy.isLockingMode(mode(context))

    /**
     * The Lock commands that wait, and those an unlock overtook while they waited. Both are stored, because the server
     * may offer a command again after the app has restarted, and an overtaken one must not lock then.
     */
    @Synchronized
    fun addWaiting(context: Context, commandId: String) = store(context, KEY_WAITING, ids(context, KEY_WAITING) + commandId)

    @Synchronized
    fun clearWaiting(context: Context): List<String> =
        ids(context, KEY_WAITING).also { store(context, KEY_WAITING, emptyList()) }

    @Synchronized
    fun withdraw(context: Context, commandIds: List<String>) {
        if (commandIds.isNotEmpty()) store(context, KEY_WITHDRAWN, ids(context, KEY_WITHDRAWN) + commandIds)
    }

    fun isWithdrawn(context: Context, commandId: String): Boolean = commandId in ids(context, KEY_WITHDRAWN)

    /** When the parent gave the newest unlock, by the server's clock. Commands without a readable time change nothing. */
    @Synchronized
    fun noteUnlock(context: Context, issuedAtIso: String?) {
        val issued = issuedMs(issuedAtIso) ?: return
        if (issued > prefs(context).getLong(KEY_UNLOCK_ISSUED, 0L)) {
            prefs(context).edit().putLong(KEY_UNLOCK_ISSUED, issued).commit()
        }
    }

    /** A Lock given before the newest unlock can still arrive after it. The unlock was the parent's last word. */
    fun isOlderThanUnlock(context: Context, issuedAtIso: String?): Boolean =
        LockEnforcementPolicy.isOlderThanUnlock(issuedMs(issuedAtIso), prefs(context).getLong(KEY_UNLOCK_ISSUED, 0L))

    private fun issuedMs(iso: String?): Long? =
        iso?.trim()?.let { runCatching { java.time.OffsetDateTime.parse(it).toInstant().toEpochMilli() }.getOrNull() }

    private fun ids(context: Context, key: String): List<String> =
        prefs(context).getString(key, null)?.split('\n')?.filter { it.isNotEmpty() }.orEmpty()

    private fun store(context: Context, key: String, ids: List<String>) {
        prefs(context).edit().putString(key, ids.distinct().takeLast(MAX_IDS).joinToString("\n")).commit()
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}

/**
 * Pure rules for re-raising the overlay (JVM-tested). The overlay must come back over anything the
 * child opens — the launcher, Recents, Settings, another app — but never over a phone call or the
 * emergency dialer, and never over our own windows (that would loop).
 */
object LockEnforcementPolicy {
    /** Both times are the server's. Without a time for the Lock it counts as new; the same time is not older. */
    fun isOlderThanUnlock(lockIssuedMs: Long?, newestUnlockMs: Long): Boolean =
        lockIssuedMs != null && lockIssuedMs < newestUnlockMs

    /** Pre-#1183 overlay mode retired by network-only pause (#1183/#1240 B2). */
    const val LEGACY_PAUSED_INTERNET_MODE = "paused_internet"

    /** Retired full-screen pause-device overlay mode removed by Bureau decision (#1454 item 5). */
    const val LEGACY_PAUSED_MODE = "paused"

    private val LOCKING_MODES = setOf("locked", BedtimeLockPolicy.MODE_BEDTIME)
    private val LEGACY_OVERLAY_MODES = setOf(LEGACY_PAUSED_INTERNET_MODE, LEGACY_PAUSED_MODE)

    /** True when [mode] is a retired full-screen pause overlay mode (`paused_internet` or `paused`). */
    fun isLegacyOverlayMode(mode: String?): Boolean = mode != null && mode in LEGACY_OVERLAY_MODES

    /** Normalizes persisted [LockState] values on upgrade: legacy pause overlay modes become `none`. */
    fun normalizeStoredMode(raw: String?): String =
        if (raw.isNullOrBlank() || isLegacyOverlayMode(raw)) LockState.MODE_NONE else raw

    /**
     * Packages the lock must never cover: in-call UI, the emergency dialer, the system UI itself.
     *
     * Issue #80: the Flip4's emergency dialer is `com.samsung.android.emergency`, and this list only
     * had AOSP's `com.android.emergency`, so the overlay covered the dialer on the one device we test
     * while the unit test passed. The first fix matched the package name and the *segment*
     * (`*.emergency`, `*.incallui`, `*.dialer`), which kept every OEM reachable — and handed a lock
     * bypass to anyone who published `com.anything.dialer` (review of #83, F1).
     *
     * The rule is now about what the OS says a package is, not what it is called:
     *   1. a **dialer role holder** is always exempt (`TelecomManager` defaults plus the system
     *      handlers of the emergency-dialer and `ACTION_DIAL` intents) — the OS assigned that role;
     *   2. otherwise a name is only a hint: the prefix/segment table still applies, but **only when
     *      the package is a system app**. A sideloaded `com.example.dialer` is a game with a name.
     * The asymmetry is deliberate: over-exempting a real dialer costs one unlocked app, blocking an
     * emergency call costs the call.
     */
    private val EXEMPT_PREFIXES = listOf(
        "com.android.incallui",
        "com.samsung.android.incallui",
        "com.google.android.incallui",
        "com.google.android.dialer",
        "com.android.dialer",
        "com.samsung.android.dialer",
        "com.android.emergency",
        "com.samsung.android.emergency",
        "com.google.android.emergency",
        "com.android.systemui",
        "com.android.phone",
        "com.samsung.android.phone",
    )

    /** Segments that name an emergency/call surface in any OEM's package namespace. */
    private val EXEMPT_SEGMENTS = setOf("emergency", "incallui", "dialer")

    /**
     * #1240 Ahmed R3 ([Sat]): hard deny-set that can NEVER bypass Lock via `alwaysAllowedApps`,
     * whatever the parent's list contains — Settings, OEM settings/security centers, package
     * installers, Play Store, and VPN dialogs (plus dynamic `CATEGORY_HOME` launchers from
     * [PackageFacts.homePackages]).
     */
    val LOCK_ALLOWLIST_DENIED_PACKAGES: Set<String> = TamperScreenPolicy.SYSTEM_PACKAGES + setOf(
        TamperScreenPolicy.VPN_DIALOG_PACKAGE,
        "com.samsung.android.settings",
        "com.coloros.safecenter",
        "com.oplus.safecenter",
        "com.oppo.safe",
        "com.vivo.permissionmanager",
        "com.huawei.systemmanager",
        "com.miui.packageinstaller",
        "com.oplus.appdetail",
        "com.android.vending",
    )

    /** True when [pkg] must never be granted a Lock exemption or shortcut through `alwaysAllowedApps`. */
    fun isLockAllowlistDenied(pkg: String?, homePackages: Set<String> = emptySet()): Boolean {
        val trimmed = pkg?.trim().orEmpty()
        if (trimmed.isEmpty()) return true
        return trimmed in LOCK_ALLOWLIST_DENIED_PACKAGES || trimmed in homePackages
    }

    /**
     * Whether [pkg] is a package the lock must never cover (issue #80, review of #83 F1), plus
     * parent-configured always-allowed apps when [alwaysAllowedPackages] is supplied (issue #1183)
     * — subject to [isLockAllowlistDenied] so Settings/installers/Play Store/launchers can never
     * become a door out of Lock (#1240 R3).
     */
    fun isExemptPackage(
        pkg: String?,
        facts: PackageFacts,
        alwaysAllowedPackages: Set<String> = emptySet(),
    ): Boolean {
        if (pkg.isNullOrBlank()) return false
        if (pkg in alwaysAllowedPackages && !isLockAllowlistDenied(pkg, facts.homePackages())) return true
        return isEmergencyOrSystemExempt(pkg, facts)
    }

    /** Emergency dialer, in-call UI and system UI only — never includes parent app allowlists. */
    private fun isEmergencyOrSystemExempt(pkg: String, facts: PackageFacts): Boolean {
        if (pkg in facts.dialerRoleHolders()) return true
        val lower = pkg.lowercase()
        // Boundary, not substring: `com.android.phonebook.game` is not `com.android.phone`.
        val named = EXEMPT_PREFIXES.any { lower == it || lower.startsWith("$it.") } ||
            lower.split('.').any { it in EXEMPT_SEGMENTS }
        return named && facts.isSystemApp(pkg)
    }

    /**
     * The home screen or another app is in front of SOS. Our own windows, Android's own, a dialer and a call are not.
     * Without a window of its own in the list the app in front needs an event ([lastEventMs]) from after [sosPausedAtMs]:
     * an older name says nothing about now.
     */
    fun isSosLeftFor(
        snapshot: WindowSnapshot,
        ownPackage: String,
        facts: PackageFacts,
        sosPausedAtMs: Long?,
        lastEventMs: (String) -> Long?,
    ): Boolean {
        val active = snapshot.activePackage
        if (active.isNullOrBlank() || active == ownPackage || isEmergencyOrSystemExempt(active, facts)) return false
        val named = lastEventMs(active)
        val isNew = sosPausedAtMs != null && named != null && named > sosPausedAtMs
        if (!isNew && snapshot.windows.none { it.packageName == active }) return false
        return snapshot.windows.mapNotNull { it.packageName }
            .none { it != "com.android.systemui" && it != ownPackage && isEmergencyOrSystemExempt(it, facts) }
    }

    /** A dialer or a call is on the screen, also behind the notification panel. */
    fun hasCallOrEmergencyWindow(snapshot: WindowSnapshot, ownPackage: String, facts: PackageFacts): Boolean =
        (snapshot.windows.map { it.packageName } + snapshot.activePackage).any { pkg ->
            !pkg.isNullOrBlank() &&
                pkg != ownPackage &&
                pkg != "com.android.systemui" &&
                isEmergencyOrSystemExempt(pkg, facts)
        }

    /**
     * Another app is in front of SOS, also behind the notification panel. The home screen is none. This counts during a
     * countdown too, where [isSosLeftFor] would let the home screen end it.
     */
    fun isAnotherAppOverSos(
        snapshot: WindowSnapshot,
        ownPackage: String,
        facts: PackageFacts,
        sosPausedAtMs: Long?,
        lastEventMs: (String) -> Long?,
    ): Boolean {
        fun isApp(pkg: String) = pkg.isNotBlank() && pkg != ownPackage && pkg != EssentialPackages.FRAMEWORK_PACKAGE &&
            pkg !in facts.homePackages() && !isEmergencyOrSystemExempt(pkg, facts)
        val active = snapshot.activePackage ?: return false
        if (active != "com.android.systemui") {
            return isApp(active) && isSosLeftFor(snapshot, ownPackage, facts, sosPausedAtMs, lastEventMs)
        }
        val visible = snapshot.windows.mapNotNull { it.packageName }.filter { it != active }
        return sosPausedAtMs != null && visible.any(::isApp) &&
            visible.none { it != ownPackage && isEmergencyOrSystemExempt(it, facts) }
    }

    /** The active window is a dialer or a call. The system UI is exempt from Lock too, but it is no dialer. */
    fun isDialerInFront(snapshot: WindowSnapshot, facts: PackageFacts): Boolean {
        val active = snapshot.activePackage ?: return false
        return active != "com.android.systemui" && isEmergencyOrSystemExempt(active, facts)
    }

    /** Only the notification panel is in sight. A running call can be behind it. */
    fun isOnlyPanelInSight(snapshot: WindowSnapshot): Boolean {
        val named = (snapshot.windows.map { it.packageName } + snapshot.activePackage).filterNot { it.isNullOrBlank() }
        return "com.android.systemui" in named &&
            named.all { it == "com.android.systemui" || it == EssentialPackages.FRAMEWORK_PACKAGE }
    }

    /** What is in sight, for the log: kinds of windows and never the name of an app. */
    fun describe(snapshot: WindowSnapshot, ownPackage: String, facts: PackageFacts): String =
        "active ${kindOf(snapshot.activePackage, ownPackage, facts)}, " +
            "windows ${snapshot.windows.map { kindOf(it.packageName, ownPackage, facts) }}"

    /** The kind of app for the log, never its name. */
    fun kindOf(pkg: String?, ownPackage: String, facts: PackageFacts): String = when {
        pkg.isNullOrBlank() -> "none"
        pkg == ownPackage -> "ours"
        pkg == "com.android.systemui" || pkg == EssentialPackages.FRAMEWORK_PACKAGE -> "android"
        pkg in facts.homePackages() -> "home"
        isEmergencyOrSystemExempt(pkg, facts) -> "dialer"
        else -> "app"
    }

    /**
     * The app that reported something last since [sinceMs], from [reportedAtMs]. Android's own windows say nothing about
     * the app behind them, and our own report can come late, from the Lock that makes room for the dialer.
     */
    fun lastReportedApp(reportedAtMs: Map<String, Long>, ownPackage: String, sinceMs: Long): String? = reportedAtMs
        .filter { (_, atMs) -> atMs >= sinceMs }
        .filterKeys { it != ownPackage && it != "com.android.systemui" && it != EssentialPackages.FRAMEWORK_PACKAGE }
        .maxByOrNull { it.value }?.key

    /**
     * The dialer is open behind the notification panel. Android leaves a window that is fully covered out of the list,
     * so the list alone cannot tell the dialer from the home screen there. [lastResumed] is the app Android opened last.
     * Without it (no usage access) the last app that reported something after the tap counts, and only while Android's own
     * windows are all there is in sight. When none did, the dialer we opened is still the last thing we know.
     */
    fun isDialerBehindPanel(
        snapshot: WindowSnapshot,
        ownPackage: String,
        facts: PackageFacts,
        lastResumed: String?,
        lastReported: String?,
    ): Boolean {
        if (snapshot.activePackage in facts.homePackages() || !mayWaitForDialer(snapshot, ownPackage, facts)) return false
        fun isDialer(pkg: String) = pkg != "com.android.systemui" && isEmergencyOrSystemExempt(pkg, facts)
        if (lastResumed != null) return isDialer(lastResumed)
        val onlyAndroid = (snapshot.windows.map { it.packageName } + snapshot.activePackage).all { pkg ->
            pkg.isNullOrBlank() || pkg == "com.android.systemui" || pkg == EssentialPackages.FRAMEWORK_PACKAGE
        }
        return onlyAndroid && (lastReported == null || isDialer(lastReported))
    }

    /**
     * Whether Lock may wait for a dialer that is opening: nothing is in sight but us, the home screen, Android's own
     * windows and the dialer. Any other app ends the wait at once.
     */
    fun mayWaitForDialer(snapshot: WindowSnapshot, ownPackage: String, facts: PackageFacts): Boolean =
        (snapshot.windows.map { it.packageName } + snapshot.activePackage).all { pkg ->
            pkg.isNullOrBlank() || pkg == ownPackage || pkg == EssentialPackages.FRAMEWORK_PACKAGE ||
                pkg in facts.homePackages() || isEmergencyOrSystemExempt(pkg, facts)
        }

    const val LOCK_ACTIVITY_CLASS: String = "com.familyshield.agent.commands.LockActivity"

    /**
     * Sentinel passed by [com.familyshield.agent.services.AccessibilityMonitorService] when our
     * own package is visible before a `TYPE_WINDOW_STATE_CHANGED` class name has been recorded and
     * no in-process lock, ring, or PIN gate is currently showing.
     */
    const val UNKNOWN_OWN_WINDOW_CLASS: String = "unknown_own_window"

    /**
     * Own-package enforcement/security activities other than [LOCK_ACTIVITY_CLASS] that must NEVER
     * be covered by a `LockActivity` re-raise when active — even if another non-exempt window is
     * visible beside them in split screen or PiP (Codex review on #1302).
     */
    val PROTECTED_OWN_CLASSES: Set<String> = setOf(
        "com.familyshield.agent.commands.RingActivity",
        "com.familyshield.agent.commands.ResetCodeActivity",
        "com.familyshield.agent.security.TamperGuardActivity",
        "com.familyshield.agent.security.TamperGuardTaskActivity",
        "com.familyshield.agent.sos.SosActivity",
    )

    /**
     * Own-package activities that are part of lock/pause/ring/PIN/SOS/reset-code enforcement and
     * stay uncovered when [LockState] is active. Matched by fully-qualified
     * `com.familyshield.agent.*` class name (independent of `applicationId`, matching
     * `RingReentryPolicy`).
     */
    val LOCK_EXEMPT_OWN_CLASSES: Set<String> = PROTECTED_OWN_CLASSES + LOCK_ACTIVITY_CLASS

    /**
     * True when [ownWindowClass] is one of our own enforcement/security screens that Lock must
     * stay behind, or `null` when no own-package class name was supplied.
     */
    fun isExemptOwnClass(ownWindowClass: String?): Boolean =
        ownWindowClass == null || ownWindowClass in LOCK_EXEMPT_OWN_CLASSES

    fun isLockingMode(mode: String?): Boolean = mode != null && mode in LOCKING_MODES

    /** Whether seeing [foregroundPackage] on top while [mode] is active means the overlay must be re-raised. */
    fun shouldReraise(
        mode: String?,
        foregroundPackage: String?,
        ownPackage: String,
        facts: PackageFacts,
        alwaysAllowedPackages: Set<String> = emptySet(),
        ownWindowClass: String? = null,
        protectedOwnScreenShowing: Boolean = false,
    ): Boolean {
        if (!isLockingMode(mode) || foregroundPackage.isNullOrBlank()) return false
        if (protectedOwnScreenShowing) return false
        if (foregroundPackage == ownPackage) return !isExemptOwnClass(ownWindowClass)
        return !isExemptPackage(foregroundPackage, facts, alwaysAllowedPackages)
    }

    /**
     * Issue #175 + #1183: the multi-window form. A blocked app can be visible without being active —
     * in the other half of a split screen or in a picture-in-picture window over the launcher — and
     * the active-window-only check never brought the overlay back over it.
     *
     * Order matters:
     * 1. An active call / emergency surface is never covered, whatever else is visible (issue #80).
     * 2. An active protected own enforcement screen ([PROTECTED_OWN_CLASSES]: PIN gate, Ring, SOS,
     *    ResetCode) is never covered, even if a secondary window is visible beside it (#1302 review).
     *    Our own non-enforcement UI (such as Child Home `PairingActivity`, osra-security#95) raises
     *    the overlay immediately.
     * 3. An active app that is neither ours nor exempt (including non-denied [alwaysAllowedPackages])
     *    raises the overlay immediately.
     * 4. An active always-allowed app (#1183) stays uncovered ONLY if no non-exempt app is visible
     *    beside it in split screen or PiP — so an always-allowed app cannot be used to prop open a
     *    blocked app in the other half of the screen.
     * 5. Our own lock overlay in PiP is not coverage either: a PiP window floats above the app
     *    behind it, so the policy allows the service to replace (and expand) it. The service bounds
     *    that retry ([OverlayRetryBudget]) because the platform may refuse to leave PiP.
     */
    fun shouldReraise(
        mode: String?,
        snapshot: WindowSnapshot,
        ownPackage: String,
        facts: PackageFacts,
        alwaysAllowedPackages: Set<String> = emptySet(),
        ownWindowClass: String? = null,
        protectedOwnScreenShowing: Boolean = false,
    ): Boolean {
        if (!isLockingMode(mode)) return false
        if (protectedOwnScreenShowing) return false
        val active = snapshot.activePackage
        if (!active.isNullOrBlank() && active != ownPackage && isEmergencyOrSystemExempt(active, facts)) {
            return false
        }
        if (active == ownPackage) {
            if (ownWindowClass in PROTECTED_OWN_CLASSES) return false
            if (!isExemptOwnClass(ownWindowClass)) return true
        }
        val activeAllowed = !active.isNullOrBlank() &&
            active != ownPackage &&
            active in alwaysAllowedPackages &&
            !isLockAllowlistDenied(active, facts.homePackages())
        if (!active.isNullOrBlank() && active != ownPackage && !activeAllowed) {
            return true
        }
        if (snapshot.windows.any { it.packageName == ownPackage && it.inPictureInPicture }) return true
        return snapshot.windows.any { window ->
            val pkg = window.packageName
            !pkg.isNullOrBlank() && pkg != EssentialPackages.FRAMEWORK_PACKAGE && if (pkg == ownPackage) {
                !isExemptOwnClass(ownWindowClass)
            } else {
                !isExemptPackage(pkg, facts, alwaysAllowedPackages)
            }
        }
    }

    /**
     * Pure decision for `ACTION_USER_PRESENT` lock recovery (osra-security#95, Codex #1302 review).
     *
     * Routes keyguard-dismissal recovery through the same emergency, call, always-allowed, and
     * protected own-screen exemptions as [shouldReraise], while raising immediately when no lock
     * screen is showing and the post-keyguard snapshot reports no active window, transient
     * `com.android.systemui` teardown, or our own package before its activity class is recorded.
     */
    fun shouldRaiseOnUserPresent(
        mode: String?,
        snapshot: WindowSnapshot,
        ownPackage: String,
        facts: PackageFacts,
        alwaysAllowedPackages: Set<String> = emptySet(),
        ownWindowClass: String? = null,
        lockScreenShowing: Boolean = false,
        protectedOwnScreenShowing: Boolean = false,
        callRinging: Boolean = false,
        inCall: Boolean = false,
        alarmRinging: Boolean = false,
    ): Boolean {
        if (!isLockingMode(mode)) return false
        if (callRinging || inCall || alarmRinging || protectedOwnScreenShowing) return false
        val active = snapshot.activePackage
        if (active == ownPackage && ownWindowClass in PROTECTED_OWN_CLASSES) return false
        if (hasCallOrEmergencyWindow(snapshot, ownPackage, facts)) return false
        if (shouldReraise(mode, snapshot, ownPackage, facts, alwaysAllowedPackages, ownWindowClass)) {
            return true
        }
        if (lockScreenShowing) return false
        val transientSystemUi = active == "com.android.systemui"
        if (!active.isNullOrBlank() && active != ownPackage && !transientSystemUi) return false
        if (active == ownPackage && ownWindowClass != null) return false
        return true
    }

    /** Minimum gap between two re-raises, so a burst of window events does not start the activity repeatedly. */
    const val RERAISE_DEBOUNCE_MS: Long = 700
}
