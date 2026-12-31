package com.familyshield.agent.location

import com.familyshield.agent.enforcement.EssentialPackages
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.enforcement.WindowBounds
import com.familyshield.agent.enforcement.WindowLayout
import com.familyshield.agent.enforcement.WindowSnapshot
import com.familyshield.agent.security.TamperScreen

/**
 * Pure decision table for #1438 (Android child location turned off):
 *
 * 1. Immediate transition detection (off -> alert + block, back on -> auto-lift + recovery alert)
 *    gated strictly on paired + initial setup completed + consent not paused.
 * 2. Strict allowlist for the system Location Settings screen and Quick Settings shade so the
 *    child can re-enable location while every other app, launcher, Settings hub, and split-screen
 *    or PiP side window stays blocked.
 *
 * Zero Android framework imports so the full matrix runs in JVM unit tests on every flavor.
 */
object LocationOffPolicy {

    const val SYSTEM_UI_PACKAGE = "com.android.systemui"
    const val SETTINGS_PACKAGE = "com.android.settings"
    const val SAMSUNG_SETTINGS_PACKAGE = "com.samsung.android.settings"
    const val GMS_PACKAGE = "com.google.android.gms"

    /** Own activities that must never be covered by LocationOffBlockActivity. */
    val EXEMPT_OWN_CLASSES: Set<String> = setOf(
        "com.familyshield.agent.location.LocationOffBlockActivity",
        "com.familyshield.agent.commands.LockActivity",
        "com.familyshield.agent.commands.RingActivity",
        "com.familyshield.agent.sos.SosActivity",
        "com.familyshield.agent.security.PinGateActivity",
        "com.familyshield.agent.security.TamperGuardActivity",
        "com.familyshield.agent.security.ResetCodeActivity",
    )

    internal val LOCATION_SETTINGS_PACKAGES: Set<String> = setOf(
        SETTINGS_PACKAGE,
        SAMSUNG_SETTINGS_PACKAGE,
    )

    /** Language-independent activity simple names that host the system Location settings page. */
    private val EXACT_LOCATION_SETTINGS_CLASSES: Set<String> = setOf(
        "LocationSettingsActivity",
        "LocationSettings",
        "MiuiLocationSettingsActivity",
        "MiuiLocationSettings",
        "LocationServicesActivity",
        "LocationServicesSettingsActivity",
        "ScanningSettingsActivity",
    )

    /** Settings host activities that can never be treated as the Location settings page. */
    private val NEVER_ALLOWED_SETTINGS_CLASSES: Set<String> = setOf(
        "SettingsHomepageActivity",
        "InstalledAppDetails",
        "InstalledAppDetailsTop",
        "ManageApplications",
        "ManageApplicationsActivity",
        "DeviceAdminAdd",
        "DeviceAdminSettings",
        "DeviceAdminSettingsActivity",
        "AccessibilitySettings",
        "AccessibilitySettingsActivity",
    )

    /** Settings fragment hosts used by AOSP / Samsung One UI / Xiaomi MIUI for ACTION_LOCATION_SOURCE_SETTINGS. */
    private val SETTINGS_FRAGMENT_HOSTS: Set<String> = setOf(
        "SubSettings",
        "MiuiSubSettings",
        "SecSubSettings",
        "OplusSubSettings",
        "SettingsActivity",
        "Settings",
    )

    /**
     * What Android shows on the way to a page of Settings: the start picture (on the Samsung A33 0.2 s before the page) and,
     * on Android 14, the main page underneath. OSRA hears only the last of several windows within 100 ms, and not always in
     * the right order, so one of these can be the last class although the page is in front. Only the window's title tells.
     */
    private val ON_THE_WAY_CLASSES: Set<String> = setOf(
        "android.widget.FrameLayout",
        "com.android.settings.homepage.DeepLinkHomepageActivity",
        "com.android.settings.homepage.DeepLinkHomepageActivityInternal",
    )

    internal fun namesNoPage(windowClass: String?): Boolean = windowClass in ON_THE_WAY_CLASSES

    /** Google Play Services dialog classes shown when turning on Location / Location Accuracy. */
    private val GMS_LOCATION_DIALOG_CLASSES: Set<String> = setOf(
        "LocationSettingsCheckerActivity",
        "LocationAccuracyActivity",
        "SettingsDialogActivity",
        "LocationSettingDialogActivity",
        "GoogleLocationSettingsActivity",
    )

    /** Unambiguous Location Settings page cues (normalized EN + unvowelled bare-alef AR). */
    private val LOCATION_PAGE_CUES: List<String> by lazy {
        listOf(
            "use location",
            "location services",
            "location access",
            "google location accuracy",
            "improve location accuracy",
            "recent location requests",
            "recent access",
            "app location permissions",
            "location permissions",
            "emergency location service",
            "wi-fi scanning",
            "wifi scanning",
            "bluetooth scanning",
            "استخدام الموقع",
            "خدمات الموقع",
            "الوصول الى الموقع",
            "دقة الموقع",
            "تحسين دقة الموقع",
            "اذونات الموقع",
            "طلبات الموقع",
            "خدمة موقع الطوارئ",
        ).map(::normalize)
    }

    /** Exact short Location page titles accepted only alongside an on/off toggle cue. */
    private val LOCATION_EXACT_TITLES: Set<String> by lazy {
        setOf(
            "location",
            "الموقع",
            "الموقع الجغرافي",
        ).map(::normalize).toSet()
    }

    private val TOGGLE_STATE_CUES: Set<String> by lazy {
        setOf(
            "on",
            "off",
            "تفعيل",
            "ايقاف",
            "مفعل",
            "متوقف",
            "تشغيل",
        ).map(::normalize).toSet()
    }

    /**
     * Settings screen markers that disqualify a fragment host even if "location" also appears
     * (e.g. App Info listing "Permissions: Location", or Settings hub search results).
     */
    private val FORBIDDEN_SETTINGS_MARKERS: List<String> by lazy {
        listOf(
            "force stop",
            "force close",
            "uninstall",
            "clear data",
            "clear storage",
            "device admin",
            "device administrator",
            "private dns",
            "accessibility",
            "all apps",
            "app info",
            "فرض الايقاف",
            "فرض ايقاف",
            "ايقاف اجباري",
            "الغاء التثبيت",
            "الغاء تثبيت",
            "محو البيانات",
            "مسح البيانات",
            "مشرف الجهاز",
            "مسوول الجهاز",
            "مسؤول الجهاز",
            "امكانية الوصول",
            "معلومات التطبيق",
            "نظام اسماء النطاقات الخاص",
        ).map(::normalize)
    }

    /** Minimum gap between two re-raises so window bursts do not spam activity launches. */
    const val RERAISE_DEBOUNCE_MS: Long = 700L

    private val EMERGENCY_OR_CALL_PREFIXES: List<String> = listOf(
        "com.android.incallui",
        "com.samsung.android.incallui",
        "com.google.android.incallui",
        "com.android.dialer",
        "com.google.android.dialer",
        "com.samsung.android.dialer",
        "com.android.phone",
        "com.samsung.android.phone",
        "com.android.server.telecom",
        "com.android.emergency",
        "com.google.android.emergency",
        "com.samsung.android.emergency",
    )

    internal fun isEmergencyOrCallExempt(pkg: String, facts: PackageFacts): Boolean {
        if (pkg in facts.dialerRoleHolders() || pkg in EssentialPackages.inCallUi) return true
        if (!facts.isSystemApp(pkg)) return false
        return EMERGENCY_OR_CALL_PREFIXES.any { pkg == it || pkg.startsWith("$it.") }
    }

    sealed interface Transition {
        /** Unpaired, setup incomplete, or consent paused: clear any stale off latch without alerting. */
        data object NotActive : Transition
        /** Location just flipped from enabled -> disabled: persist off episode, alert parent, show block. */
        data class TurnedOff(val eventAtMs: Long) : Transition
        /** Location remains disabled: keep enforcing full-screen block without re-alerting. */
        data object StillOff : Transition
        /** Location flipped from disabled -> enabled: clear off episode, lift block, alert parent. */
        data class TurnedBackOn(val eventAtMs: Long) : Transition
        /** Location remains enabled: no-op (fresh boot with location on never fires a recovery alert). */
        data object StillOn : Transition
    }

    /** Why the block is shown. For the log: it names no app and carries no text of a page. */
    enum class RaiseReason {
        OTHER_APP,
        SECOND_WINDOW,
        OWN_PICTURE_IN_PICTURE,
        SETTINGS_PROTECTED_PAGE,
        SETTINGS_OTHER_CLASS,
        SETTINGS_OTHER_WORDS,
        SETTINGS_NOT_READABLE,
        SETTINGS_NOT_RECOGNISED,
    }

    data class EnforcementPresentation(
        val shouldRaise: Boolean,
        val coveredWindows: Set<WindowBounds>,
        val reason: RaiseReason? = null,
    )

    /**
     * How far the page is that our own button opened, see [LocationPageOpening].
     * [CLASS_UNKNOWN]: Settings haven't named the page yet. [CONTENT_UNKNOWN]: named, but it may still be empty.
     */
    enum class PageLoad { DONE, CLASS_UNKNOWN, CONTENT_UNKNOWN }

    fun evaluateTransition(
        previouslyOff: Boolean,
        locationEnabled: Boolean,
        paired: Boolean,
        setupCompleted: Boolean,
        consentPaused: Boolean,
        nowMs: Long,
    ): Transition {
        if (!paired || !setupCompleted || consentPaused) return Transition.NotActive
        return when {
            !locationEnabled && !previouslyOff -> Transition.TurnedOff(nowMs)
            !locationEnabled && previouslyOff -> Transition.StillOff
            locationEnabled && previouslyOff -> Transition.TurnedBackOn(nowMs)
            else -> Transition.StillOn
        }
    }

    /**
     * True only when the active foreground surface is the system Location settings page (or Google
     * Location Accuracy dialog) and is NOT a tamper/protection screen or general Settings page.
     */
    fun isAllowedLocationSettingsWindow(
        packageName: String?,
        windowClass: String?,
        visibleTexts: List<CharSequence?> = emptyList(),
        tamperScreen: TamperScreen = TamperScreen.NONE,
        windowTitle: CharSequence? = null,
        page: LocationSettingsPage? = null,
        load: PageLoad = PageLoad.DONE,
    ): Boolean = refusal(packageName, windowClass, visibleTexts, tamperScreen, windowTitle, page, load) == null

    /** Null when the window is the Location settings page, else why it isn't. */
    private fun refusal(
        packageName: String?,
        windowClass: String?,
        visibleTexts: List<CharSequence?>,
        tamperScreen: TamperScreen,
        windowTitle: CharSequence?,
        page: LocationSettingsPage?,
        load: PageLoad,
    ): RaiseReason? {
        if (tamperScreen != TamperScreen.NONE) return RaiseReason.SETTINGS_PROTECTED_PAGE
        if (packageName.isNullOrBlank()) return RaiseReason.OTHER_APP

        val simple = simpleName(windowClass)
        if (packageName == GMS_PACKAGE) {
            if (simple == null) return RaiseReason.OTHER_APP
            if (simple in GMS_LOCATION_DIALOG_CLASSES) return null
            val lower = simple.lowercase()
            val isDialog = lower.contains("location") &&
                (lower.contains("setting") || lower.contains("accuracy") || lower.contains("dialog"))
            return if (isDialog) null else RaiseReason.OTHER_APP
        }

        if (packageName !in LOCATION_SETTINGS_PACKAGES) return RaiseReason.OTHER_APP
        // Until Settings name the page our button opened, the class we know belongs to an older page.
        if (load != PageLoad.CLASS_UNKNOWN) {
            if (simple != null && simple in NEVER_ALLOWED_SETTINGS_CLASSES) return RaiseReason.SETTINGS_OTHER_CLASS
            if (simple != null && simple in EXACT_LOCATION_SETTINGS_CLASSES) return null

            val isFragmentHost = simple == null || simple in SETTINGS_FRAGMENT_HOSTS || namesNoPage(windowClass)
            if (!isFragmentHost) return RaiseReason.SETTINGS_OTHER_CLASS
        }

        val normalized = visibleTexts
            .mapNotNull { it?.toString()?.let(::normalize)?.takeIf(String::isNotEmpty) }
        val joined = normalized.joinToString("\n")
        if (FORBIDDEN_SETTINGS_MARKERS.any { joined.contains(it) }) return RaiseReason.SETTINGS_OTHER_WORDS
        if (load == PageLoad.CLASS_UNKNOWN) return null
        if (page?.isTitle(windowTitle) == true) return null
        if (load == PageLoad.CONTENT_UNKNOWN && normalized.isEmpty() && windowTitle.isNullOrBlank()) return null
        if (namesNoPage(windowClass)) return RaiseReason.SETTINGS_OTHER_CLASS
        if (normalized.isEmpty()) return RaiseReason.SETTINGS_NOT_READABLE
        if (LOCATION_PAGE_CUES.any { joined.contains(it) }) return null

        val hasExactLocationTitle = normalized.any { it in LOCATION_EXACT_TITLES }
        val hasToggleCue = normalized.any { it in TOGGLE_STATE_CUES }
        return if (hasExactLocationTitle && hasToggleCue) null else RaiseReason.SETTINGS_NOT_RECOGNISED
    }

    /** How long to wait before the block is started again, 0 for now. Both times are `SystemClock.uptimeMillis`. */
    fun reraiseInMs(nowMs: Long, lastMs: Long?): Long =
        if (lastMs == null) 0L else (RERAISE_DEBOUNCE_MS - (nowMs - lastMs)).coerceIn(0L, RERAISE_DEBOUNCE_MS)

    /**
     * Decides whether `LocationOffBlockActivity` must be raised (and whether any secondary
     * split-screen or PiP windows must be covered) while system location is off.
     */
    fun presentation(
        locationOffActive: Boolean,
        lockActive: Boolean,
        ringing: Boolean,
        keyguardLocked: Boolean,
        protectedOwnScreenShowing: Boolean,
        snapshot: WindowSnapshot,
        fallbackPackage: String?,
        activeWindowClass: String?,
        activeVisibleTexts: List<CharSequence?>,
        tamperScreen: TamperScreen,
        ownPackage: String,
        ownWindowClass: String?,
        facts: PackageFacts,
        activeWindowTitle: CharSequence? = null,
        page: LocationSettingsPage? = null,
        load: PageLoad = PageLoad.DONE,
        /** The page Settings named since the tap. Only read when they are beside our own page. */
        namedPage: LocationPageOpening.Page? = null,
    ): EnforcementPresentation {
        if (!locationOffActive || lockActive || ringing || keyguardLocked || protectedOwnScreenShowing) {
            return EnforcementPresentation(shouldRaise = false, coveredWindows = emptySet())
        }

        val active = snapshot.activePackage?.takeIf { it.isNotBlank() } ?: fallbackPackage
        val refusal = refusal(active, activeWindowClass, activeVisibleTexts, tamperScreen, activeWindowTitle, page, load)
        val activeIsAllowedLocationSettings = refusal == null

        val activeExempt = when {
            // Between two pages no window is in front for a moment. The page is looked at again when its time ends.
            active.isNullOrBlank() -> load == PageLoad.CLASS_UNKNOWN
            active == SYSTEM_UI_PACKAGE -> true
            active == ownPackage -> ownWindowClass in EXEMPT_OWN_CLASSES
            isEmergencyOrCallExempt(active, facts) -> true
            activeIsAllowedLocationSettings -> true
            else -> false
        }

        val ownInPip = snapshot.windows.any { it.packageName == ownPackage && it.inPictureInPicture }

        // Check every visible window so split-screen or PiP cannot prop open a blocked app beside
        // Location Settings or Quick Settings.
        val secondaryBlockedBounds = mutableSetOf<WindowBounds>()
        var hasSecondaryBlockedWindow = false
        for (window in snapshot.windows) {
            val pkg = window.packageName
            if (pkg.isNullOrBlank() || pkg == EssentialPackages.FRAMEWORK_PACKAGE) continue
            val exemptWindow = when {
                pkg == SYSTEM_UI_PACKAGE -> true
                pkg == ownPackage -> !window.inPictureInPicture && ownWindowClass in EXEMPT_OWN_CLASSES
                isEmergencyOrCallExempt(pkg, facts) -> true
                activeIsAllowedLocationSettings && pkg == active && !window.inPictureInPicture -> true
                // The page our button opened is already there while our own page is still the active one. Once
                // Settings have named it, it has to be exactly that page.
                load != PageLoad.DONE && active == ownPackage && pkg in LOCATION_SETTINGS_PACKAGES &&
                    !window.inPictureInPicture ->
                    (namedPage == null || namedPage.packageName == pkg &&
                        simpleName(namedPage.windowClass) in EXACT_LOCATION_SETTINGS_CLASSES)
                else -> false
            }
            if (!exemptWindow) {
                hasSecondaryBlockedWindow = true
                if (snapshot.layout != WindowLayout.NORMAL && (window.inPictureInPicture || pkg != active)) {
                    window.bounds?.takeUnless(WindowBounds::isEmpty)?.let(secondaryBlockedBounds::add)
                }
            }
        }

        val reason = when {
            !activeExempt -> refusal ?: RaiseReason.OTHER_APP
            ownInPip -> RaiseReason.OWN_PICTURE_IN_PICTURE
            hasSecondaryBlockedWindow && !activeIsAllowedLocationSettings && active != SYSTEM_UI_PACKAGE ->
                RaiseReason.SECOND_WINDOW
            else -> null
        }
        return EnforcementPresentation(
            shouldRaise = reason != null,
            coveredWindows = secondaryBlockedBounds,
            reason = reason,
        )
    }

    internal fun simpleName(windowClass: String?): String? {
        if (windowClass.isNullOrBlank()) return null
        val afterDot = windowClass.substringAfterLast('.')
        return afterDot.substringAfterLast('$').takeIf { it.isNotBlank() }
    }

    internal fun normalize(raw: String): String {
        val sb = StringBuilder(raw.length)
        for (ch in raw.trim()) {
            when (ch) {
                '\u0622', '\u0623', '\u0625', '\u0671' -> sb.append('\u0627')
                '\u0649' -> sb.append('\u064A')
                '\u0629' -> sb.append('\u0647')
                in '\u064B'..'\u065F', '\u0670', '\u0640' -> {}
                else -> sb.append(ch.lowercaseChar())
            }
        }
        return sb.toString().replace(Regex("\\s+"), " ").trim()
    }
}
