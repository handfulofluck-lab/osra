package com.familyshield.agent.enforcement

import com.familyshield.agent.BuildConfig

/**
 * The packages the **app-block overlay** ([BlockActivity]) must never cover: the launcher, the system
 * UI, the call surfaces (dialers, the emergency dialer, in-call UI, telephony) and the agent itself.
 *
 * Issue #165: before this, only the fail-closed path ([com.familyshield.agent.data.RuleRepository])
 * knew about essential packages, and the rules path did not. A bedtime rule is evaluated for whatever
 * is in the foreground, so it answered BLOCK for the home screen and the overlay followed the launcher
 * — the child could not press Home, reach the dialer, or be told what would still work. The set now
 * lives in one place and every path that can raise [BlockActivity] consults it:
 *
 * - [com.familyshield.agent.data.RuleRepository.evaluate] answers ALLOW for these packages before any
 *   rule (bedtime, allow-list, school, pause, blocklist, screen time) is consulted;
 * - [AppBlocker] re-checks with [PackageFacts], which also covers the packages only the OS can name:
 *   the current HOME handler and a system dialer the table has not seen yet.
 *
 * This is the same stance as the lock's exemption (`LockEnforcementPolicy`): over-exempting a real
 * launcher or dialer costs one reachable screen, covering one costs the child the phone. It is *not*
 * the lock: `LockEnforcementPolicy` deliberately still re-raises the lock over the launcher, and its
 * tests pin that.
 *
 * **Issue #192: the set is explicit, never a namespace prefix.** Until this fix the agent's own name
 * was matched with `startsWith("com.familyshield.")`, so any package in that namespace — including a
 * sideloaded `com.familyshield.notanapp` — was exempt from every block rule. Package names are global
 * only by convention. [OWN_PACKAGE] is the one package this app is built under; every component it
 * legitimately fronts lives in it (see below), so exactly one name is exempt.
 *
 * **Reopened 2026-10-19: the set was right, its input was wrong.** On the Flip4 (Android 16, WM-Shell)
 * the Home transition arrives as an accessibility event whose `packageName` is [FRAMEWORK_PACKAGE],
 * not the launcher's, so the decision asked this set about `android` — a name it must not contain —
 * and the overlay covered the launcher (`C:\KARIM\tr-kimi\hw-2026-10-19\RESULTS-165.md`). The package
 * a decision is made from is now resolved from the window actually in front by [foregroundPackage],
 * with the event's package only as a hint. Do **not** add [FRAMEWORK_PACKAGE] to [EXACT]: the framework
 * package fronts dialogs and other shell surfaces, so that would exempt far more than Home.
 */
object EssentialPackages {

    /**
     * The Android framework package. Accessibility events that belong to no app — the WM-Shell Home
     * transition is one — are reported under it, so it names a *window kind*, never a blockable app.
     */
    const val FRAMEWORK_PACKAGE: String = "android"

    /**
     * The agent's own application package (`applicationId` in `app/build.gradle.kts`, shared by the
     * `play` and `full` flavours).
     *
     * Android has no per-component package: every window the agent legitimately fronts is this one
     * package. The surfaces, all declared in `app/src/main/AndroidManifest.xml` (plus the Full-only
     * notification listener in `app/src/full/AndroidManifest.xml`), are the overlay and lock activities
     * ([com.familyshield.agent.enforcement.BlockActivity],
     * [com.familyshield.agent.commands.LockActivity], [com.familyshield.agent.commands.RingActivity]),
     * SOS ([com.familyshield.agent.sos.SosActivity]), the tamper guard
     * ([com.familyshield.agent.security.TamperGuardActivity]), pairing
     * ([com.familyshield.agent.setup.PairingActivity],
     * [com.familyshield.agent.setup.PairQrScanActivity]), and the services/receivers the OS starts
     * (`AccessibilityMonitorService`, `LocationService`, `FilterVpnService`, `BootReceiver`, …).
     *
     * Issue #192: this is an explicit allow-list entry, not a namespace prefix. Do not replace it with
     * a `startsWith` / shorter-string test and do not add a sibling `com.familyshield.*` name unless it
     * is actually ours: the Full build is sideloaded, so a child can install a package called
     * `com.familyshield.notanapp`.
     *
     * **Derived, never written (2026-10-29).** It used to be the literal `"com.familyshield.agent"`,
     * which silently tied this security list to a build file: when Karim changed the Play identity to
     * `com.osratech.child` the agent would have stopped treating its own windows as essential and could
     * have blocked its own overlay and lock screens. The value now comes from
     * [com.familyshield.agent.BuildConfig.APPLICATION_ID] — the same field the manifest is built from —
     * so it cannot disagree with what the OS installed. The Kotlin package is still
     * `com.familyshield.agent`; only the installed identity changed.
     */
    val OWN_PACKAGE: String = BuildConfig.APPLICATION_ID

    /**
     * Exact package names. A name here is exempt without asking the OS, because the JVM rule path has
     * no `PackageManager`. Names are OEM-specific by nature; [isEssential] with [PackageFacts] adds the
     * OS-assigned HOME/dialer roles and a system-gated fallback for names this table does not know.
     */
    val EXACT: Set<String> = setOf(
        OWN_PACKAGE,
        "com.android.systemui",
        "com.android.settings",
        "com.android.phone",
        "com.android.server.telecom",
        "com.samsung.android.phone",
        "com.android.dialer",
        "com.google.android.dialer",
        "com.samsung.android.dialer",
        "com.android.emergency",
        "com.google.android.emergency",
        "com.samsung.android.emergency",
        "com.android.incallui",
        "com.google.android.incallui",
        "com.samsung.android.incallui",
        "com.android.launcher3",
        "com.google.android.apps.nexuslauncher",
        "com.sec.android.app.launcher",
    )

    /**
     * Platform in-call UI packages that post an incoming call's notification (`#851` / `#828`).
     * On One UI, `com.samsung.android.incallui` posts the incoming-call `CATEGORY_CALL` notice while
     * `TelecomManager.defaultDialerPackage` answers `com.samsung.android.dialer`.
     */
    val inCallUi: Set<String> = setOf(
        "com.android.incallui",
        "com.google.android.incallui",
        "com.samsung.android.incallui",
    )

    /**
     * #1442: synthetic counter bucket for unlocked screen-on time spent on OSRA Home
     * (`PairingActivity`). Included in [sumDailyBudgetMinutes] and `TelemetryDto.totalMinutes`
     * so Child Home and Parent "used today" stay in lockstep, while omitted from per-app
     * `TelemetryDto.appUsage` ("Top apps") and distinct from [OWN_PACKAGE] (which closes blocked-app
     * intervals on enforcement overlays per #284).
     */
    val SCREEN_ON_HOME_BUCKET: String = "$OWN_PACKAGE.screen_on"

    /**
     * Issue #1283 / #1442: OS chrome packages that must not be backfilled from Android's
     * `UsageStatsManager` (whose `INTERVAL_DAILY` buckets can include AOD/standby time on OEM
     * devices). Interactive screen-on time on these packages IS counted in [sumDailyBudgetMinutes]
     * per Ahmed and Karim's 2 Dec decision (#1442).
     */
    val DAILY_BUDGET_EXCLUDED_PACKAGES: Set<String> = setOf(
        OWN_PACKAGE,
        "com.android.systemui",
        "com.android.settings",
        "com.android.launcher3",
        "com.google.android.apps.nexuslauncher",
        "com.sec.android.app.launcher",
        "com.miui.home",
        "com.mi.android.globallauncher",
        "com.huawei.android.launcher",
        "com.hihonor.android.launcher",
        "com.oppo.launcher",
        "com.coloros.launcher",
        "com.oneplus.launcher",
        "com.bbk.launcher2",
        "com.transsion.hilauncher",
    )

    /** True when [packageId] is OS chrome skipped during `UsageStatsManager` backfill. */
    fun isExcludedFromDailyBudget(packageId: String?): Boolean {
        if (packageId.isNullOrBlank()) return false
        return packageId in DAILY_BUDGET_EXCLUDED_PACKAGES
    }

    /**
     * #1442 (Ahmed & Karim decision, 2 Dec): sums today's screen-on minutes across all recorded
     * foreground time — including OSRA Home ([SCREEN_ON_HOME_BUCKET]), launcher, Settings, and
     * ordinary apps — while [isEssential] keeps essential surfaces uncovered by the block screen.
     * Single source of truth for daily-budget display, live activity, and enforcement.
     */
    fun sumDailyBudgetMinutes(minutesUsedToday: Map<String, Int>): Int =
        minutesUsedToday.values.sumOf { it.coerceAtLeast(0) }

    /**
     * Issue #1096 (Ahmed's child-2 run, Redmi/MIUI, 24 Nov): the screens a child must reach to finish
     * setup or answer a permission prompt. Pairing a child after 21:00 let the default Bedtime routine
     * cover Xiaomi's Security app (`com.miui.securitycenter`), which hosts the Autostart and permission
     * screens OSRA itself asks the child to open, so setup could not finish until 07:00.
     *
     * These names are exempt **only when the OS says they are system apps** ([isEssential] with
     * [PackageFacts]). They are not in [EXACT]: the Full build is sideloaded, and a child can install a
     * package called `com.miui.securitycenter` on a phone that is not a Xiaomi (review of #83 F1: a name
     * the child can choose must not buy an exemption). `com.android.settings` stays in [EXACT] as before.
     *
     * Exempting these costs no more than Settings already does: the tamper guard, not the block overlay,
     * is what protects the agent's own permissions and device-admin state on these screens.
     */
    val SYSTEM_SETUP_SURFACES: Set<String> = setOf(
        // Android permission prompts (AOSP and Google builds).
        "com.android.permissioncontroller",
        "com.google.android.permissioncontroller",
        "com.android.packageinstaller",
        "com.google.android.packageinstaller",
        // Xiaomi / Redmi / POCO (MIUI, HyperOS): Autostart, battery saver, other permissions.
        "com.miui.securitycenter",
        "com.miui.powerkeeper",
        "com.lbe.security.miui",
        // Samsung device care (battery "never sleeping apps").
        "com.samsung.android.lool",
        "com.samsung.android.sm.devicesecurity",
        // OPPO / realme / OnePlus (ColorOS, OxygenOS).
        "com.coloros.safecenter",
        "com.oplus.safecenter",
        "com.coloros.oppoguardelf",
        "com.oneplus.security",
        // vivo / iQOO.
        "com.iqoo.secure",
        "com.vivo.permissionmanager",
        // Huawei / Honor.
        "com.huawei.systemmanager",
        "com.hihonor.systemmanager",
        // Transsion (TECNO, Infinix, itel), common in launch markets.
        "com.transsion.phonemaster",
    )

    /**
     * True when [packageId] is on the static essential set.
     *
     * NOTE: a name is a *hint* here, not a role. `com.anything.dialer` is NOT exempt by name — review
     * of #83 (F1) established that a name the child can choose must not buy an exemption. The same
     * applies to our own namespace: only [OWN_PACKAGE] is exempt, not every `com.familyshield.*` name
     * (issue #192). The system-gated segment match lives in [isEssential] with [PackageFacts].
     */
    fun isEssential(packageId: String?): Boolean {
        if (packageId.isNullOrBlank()) return false
        return packageId in EXACT
    }

    /**
     * OS-aware form used on the hot path: the static set above, the package that currently holds the
     * HOME role (whatever it is called), and the call surfaces the OS itself assigned — the default
     * dialer, the emergency-dialer / `ACTION_DIAL` handlers, and the name hints that are system apps.
     *
     * A HOME handler is exempt unconditionally, even one the user installed: blocking it would leave
     * the device with no home screen and the overlay with nowhere to send "Exit to Home screen".
     */
    fun isEssential(packageId: String?, facts: PackageFacts): Boolean {
        if (packageId.isNullOrBlank()) return false
        if (isEssential(packageId)) return true
        if (packageId in facts.homePackages()) return true
        if (packageId in SYSTEM_SETUP_SURFACES && facts.isSystemApp(packageId)) return true
        return LockEnforcementPolicy.isExemptPackage(packageId, facts)
    }

    /**
     * The package a block decision is about, given the accessibility event's package (a **hint**) and
     * the package of the window actually in front (**the authority**).
     *
     * Issue #165, reopened on the Flip4: the Home transition is reported under [FRAMEWORK_PACKAGE], so
     * deciding from the event package answered BLOCK for a screen that is not an app and the overlay
     * covered the launcher. The window in front is resolved first; the event package is used only when
     * the window is unknown, and it is never trusted when it is [FRAMEWORK_PACKAGE] itself.
     *
     * `null` means "no app can be named": the caller must **not** raise a block overlay for it. This is
     * the deliberately narrow trade — the framework package fronts dialogs and shell surfaces too, so
     * treating the name as an app would either exempt much more than Home (if added to the set) or
     * cover things that are not apps (if not). Nothing is blocked on the strength of `android` alone;
     * a real app's event still names that app.
     */
    fun foregroundPackage(eventPackage: String?, windowPackage: String?): String? {
        if (!windowPackage.isNullOrBlank() && windowPackage != FRAMEWORK_PACKAGE) return windowPackage
        if (!eventPackage.isNullOrBlank() && eventPackage != FRAMEWORK_PACKAGE) return eventPackage
        return null
    }

    /**
     * Issue #175: every package the block decision must be run on, in priority order — the active
     * window first, then the other visible application windows (a split sibling, a PiP video).
     *
     * Before this the service judged only the active window, so a blocked app that was visible but
     * not active was never named: with a YouTube video in PiP over Home the active window is the
     * launcher (essential, ALLOW), and in split screen tapping the essential half did the same.
     *
     * The static names this set already exempts are filtered here; the OS-assigned roles (HOME,
     * dialer) are applied by [RuleRepository.decide] with [PackageFacts], which is why this function
     * needs no `PackageManager` and stays JVM-testable.
     */
    fun blockCandidates(active: String?, visible: List<VisibleWindow>): List<String> {
        val candidates = LinkedHashSet<String>()
        fun add(packageId: String?) {
            if (packageId.isNullOrBlank()) return
            if (packageId == FRAMEWORK_PACKAGE) return
            if (isEssential(packageId)) return
            candidates.add(packageId)
        }
        add(active)
        visible.forEach { add(it.packageName) }
        return candidates.toList()
    }
}
