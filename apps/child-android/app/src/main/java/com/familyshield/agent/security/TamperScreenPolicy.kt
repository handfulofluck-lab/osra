package com.familyshield.agent.security

import com.familyshield.agent.setup.BatteryListPage

/**
 * Pure classifier for the OS screens a child uses to strip the agent's protection (ADR-0010 §3):
 * the Settings "deactivate device admin" confirmation, the package installer's uninstall dialog and
 * the App-info page (force stop / uninstall / clear data) for OUR package. Free of Android types so
 * the decision table is unit-tested on the JVM; [com.familyshield.agent.services.AccessibilityMonitorService]
 * feeds it the foreground package and the visible texts.
 *
 * Matching is deliberately conservative: a screen counts only when it is in a system package AND the
 * agent is named on it (label or package name) AND it is a protection screen. That last part is read
 * from the window's class first, which does not depend on the phone's language, and from a removal
 * verb in English or Arabic second. A Settings page that merely lists apps, or the admin list without
 * our row expanded, is not a tamper screen.
 */
/**
 * [LAUNCHER_UNINSTALL] (#1530) is classified by [LauncherUninstallPolicy], never by [TamperScreenPolicy.classify]: the
 * home screen's own uninstall, on launchers that delete without opening the package installer (MIUI / HyperOS).
 */
enum class TamperScreen { NONE, DEACTIVATE_ADMIN, UNINSTALL, APP_INFO, PROTECTION_SETTINGS, SPECIAL_ACCESS, PRIVATE_DNS, SPACE_SETUP, VPN_CONSENT, LAUNCHER_UNINSTALL }

/**
 * Which rule inside [TamperScreenPolicy] produced a [TamperScreen] verdict (#1206 7607083461).
 * Logged alongside the simple window class and symbolic word-list name — never raw screen text.
 */
enum class TamperMatchRule {
    NONE,
    VPN_CONSENT_CLASS,
    VPN_CONSENT_TITLE_WORDS,
    VPN_DISCONNECT_WORDS,
    SPACE_SETUP_CLASS,
    PRIVATE_DNS_WORDS,
    SERVICE_DESCRIPTION_TEXT,
    PERMISSION_MANAGEMENT_CLASS,
    CLASS_ADMIN,
    CLASS_UNINSTALL,
    CLASS_APP_INFO,
    CLASS_PROTECTION_SETTINGS,
    CLASS_SPECIAL_ACCESS,
    WORDS_SPECIAL_ACCESS,
    WORDS_ADMIN_DEACTIVATE,
    WORDS_UNINSTALL,
    WORDS_APP_INFO,
}

/** Structured classification outcome carrying zero-PII diagnostic provenance. */
data class TamperClassification(
    val screen: TamperScreen,
    val rule: TamperMatchRule = TamperMatchRule.NONE,
    /** Symbolic word-list identifier when [rule] matched by words (e.g. `"UNINSTALL_VERBS"`), never raw screen text. */
    val wordList: String? = null,
) {
    /** High-level rule category for log filtering: `"class"`, `"words"`, or `"none"`. */
    val ruleKind: String
        get() = when (rule) {
            TamperMatchRule.NONE -> "none"
            TamperMatchRule.VPN_CONSENT_CLASS,
            TamperMatchRule.SPACE_SETUP_CLASS,
            TamperMatchRule.PERMISSION_MANAGEMENT_CLASS,
            TamperMatchRule.CLASS_ADMIN,
            TamperMatchRule.CLASS_UNINSTALL,
            TamperMatchRule.CLASS_APP_INFO,
            TamperMatchRule.CLASS_PROTECTION_SETTINGS,
            TamperMatchRule.CLASS_SPECIAL_ACCESS -> "class"
            TamperMatchRule.VPN_CONSENT_TITLE_WORDS,
            TamperMatchRule.VPN_DISCONNECT_WORDS,
            TamperMatchRule.PRIVATE_DNS_WORDS,
            TamperMatchRule.SERVICE_DESCRIPTION_TEXT,
            TamperMatchRule.WORDS_SPECIAL_ACCESS,
            TamperMatchRule.WORDS_ADMIN_DEACTIVATE,
            TamperMatchRule.WORDS_UNINSTALL,
            TamperMatchRule.WORDS_APP_INFO -> "words"
        }
}

object TamperScreenPolicy {

    const val VPN_DIALOG_PACKAGE = "com.android.vpndialogs"

    // Android platform strings, VpnDialogs/res/values{,-ar}/strings.xml.
    private val VPN_CONSENT_TITLES = setOf("connection request", "طلب الاتصال")
    private val VPN_DISCONNECT_ACTIONS = setOf("disconnect", "قطع الاتصال")

    /** System packages that host the three screens (AOSP, Google, Samsung and Xiaomi/MIUI variants). */
    internal val SYSTEM_PACKAGES = setOf(
        "com.android.settings",
        "com.android.packageinstaller",
        "com.google.android.packageinstaller",
        "com.samsung.android.packageinstaller",
        "com.miui.packageinstaller",
        "com.miui.globalpackageinstaller",
        "com.miui.securitycenter",
        // osra-security#30: the Permission manager lives in its own package on Android 11 and later.
        "com.android.permissioncontroller",
        "com.google.android.permissioncontroller",
        "com.samsung.android.permissioncontroller",
    )

    // Secondary signal: the words on the screen, in every language the agent ships (English as before,
    // Arabic added for the first markets). Arabic entries are written unvowelled and with a bare alef,
    // because [normalize] folds the screen's text the same way. A fallback for OEM screens whose class
    // is not in [ADMIN_CLASSES] / [UNINSTALL_CLASSES] / [APP_INFO_CLASSES], never the only check.
    private val DEACTIVATE_VERBS = listOf(
        "deactivate", "turn off", "remove", "disable",
        "الغاء تنشيط", "الغاء التنشيط", "ايقاف", "ازالة", "تعطيل",
        // osra-security#5 (Flip4, One UI, ar-EG): the admin sheet's verb. Never bare «إلغاء», which is Cancel.
        "الغاء التفعيل", "الغاء تفعيل",
    )
    private val UNINSTALL_VERBS = listOf(
        "uninstall", "remove app", "delete app",
        "الغاء تثبيت", "الغاء التثبيت", "ازالة التثبيت", "ازالة تثبيت", "حذف التطبيق",
    )
    // The Flip4's force-stop button reads «إيقاف إجباري» and its dialog title «توقف إجباري».
    private val FORCE_STOP_VERBS = listOf("force stop", "فرض الايقاف", "فرض ايقاف", "ايقاف اجباري", "توقف اجباري")
    private val APP_INFO_VERBS = FORCE_STOP_VERBS + listOf(
        "force close", "clear data", "clear storage", "uninstall",
        "محو البيانات", "مسح البيانات", "محو مساحة التخزين", "مسح مساحة التخزين", "الغاء التثبيت", "الغاء تثبيت",
    )
    private val ADMIN_WORDS = listOf(
        "device admin", "device administrator", "admin app", "device management",
        "مشرف الجهاز", "مسوول الجهاز", "مسؤول الجهاز", "ادارة الجهاز",
    )
    /** Plan 1.6/1.4: the Private DNS dialog — a named provider bypasses the DNS sinkhole, so it is a protection screen too. */
    private val PRIVATE_DNS_WORDS = listOf(
        "private dns provider hostname", "private dns",
        "نظام اسماء النطاقات الخاص", "dns خاص", "dns الخاص",
    )
    private val PRIVATE_DNS_FIELDS = listOf("hostname", "provider", "dns.google", "cloudflare-dns", "اسم المضيف", "مزود")

    // Primary signal: what the window IS, not what it says (osra-security#5). The class of the
    // TYPE_WINDOW_STATE_CHANGED event, matched on its simple name so the AOSP, Google and OEM packages
    // of the same activity all match. These do not depend on the phone's language.
    // The admin sheet serves activation AND deactivation under one class (AOSP `DeviceAdminAdd`, Samsung
    // `SecDeviceAdminAdd`, seen on the Flip4), so it counts only while our admin is active ([classify]).
    internal val ADMIN_CLASSES = setOf("DeviceAdminAdd", "SecDeviceAdminAdd")
    // The admin LIST is never a protection screen; in Arabic its intro text carries «إلغاء تفعيل» and the list
    // names us, so the word path would misfire without this.
    internal val NEVER_CLASSES = setOf(
        "DeviceAdminSettingsActivity",
        // Review of osra-security#29/#30: the list of every installed service and the runtime permission dialog.
        // Gating the list would block access to assistive tools (ADR-0021), and the runtime prompt is what a
        // parent answers while setting the phone up — a gate there would block onboarding itself.
        "SecAccessibilityInstalledAppsActivity",
        "AccessibilitySettingsActivity",
        "GrantPermissionsActivity",
        // Redmi 04:44 & 13:38 (#1206 7617798274): USB preference/mode chooser pages launched by Settings on
        // USB_STATE (plugging/unplugging a charger) are never uninstall or protection screens.
        "UsbDetailsActivity",
        "UsbModeChooserActivity",
        "UsbDefaultActivity",
    )
    internal val UNINSTALL_CLASSES = setOf("UninstallerActivity")
    internal val APP_INFO_CLASSES = setOf(
        "InstalledAppDetails",
        "InstalledAppDetailsTop",
        "AppInfoDashboardActivity",
        "ApplicationsDetailsActivity",
    )

    /**
     * osra-security#29, Part 2 (Antigravity's scope, agreed on #813): the *other* system surfaces that decide what
     * the agent may do — drawing over other apps, reading usage, reading notifications, and the VPN entry. Each is a
     * page that names us and carries one of these phrases.
     *
     * Antigravity's Flip4 pass at `e131c080` found that words alone are not enough: the lists have a **Search apps**
     * bar, and while it is open the toolbar title is replaced by "Search apps", so the one phrase that identified the
     * page is gone and the child can toggle us off with no PIN. The five list pages do have their own top-level
     * `Settings$*` activity classes (One UI 8.0 and AOSP), so [SPECIAL_ACCESS_CLASSES] identifies them
     * language-independently and whatever the toolbar says. The VPN gear page is `SubSettings` and split-screen
     * passes a null class, so the words still carry those.
     */
    enum class SpecialAccess { OVERLAY, USAGE, NOTIFICATIONS, VPN, BATTERY, OWN_NOTICES }

    /**
     * The five pages whose activity class names the access, from the Flip4 pass (One UI 8.0, SDK 36) and AOSP. A class
     * match is language-independent and survives the Search bar, which is exactly what the words could not do.
     */
    private val SPECIAL_ACCESS_CLASSES: Map<String, SpecialAccess> = mapOf(
        "OverlaySettingsActivity" to SpecialAccess.OVERLAY,
        "UsageAccessSettingsActivity" to SpecialAccess.USAGE,
        "AppUsageAccessSettingsActivity" to SpecialAccess.USAGE,
        "NotificationAccessSettingsActivity" to SpecialAccess.NOTIFICATIONS,
        "NotificationAccessDetailsActivity" to SpecialAccess.NOTIFICATIONS,
        // osra-security#219: OSRA's own notification page and its channel page. Android also opens both in a shared
        // host class, where [isOwnNoticePage] knows them by our own texts.
        "AppNotificationSettingsActivity" to SpecialAccess.OWN_NOTICES,
        "ChannelNotificationSettingsActivity" to SpecialAccess.OWN_NOTICES,
        // ADR-0098: the list where OSRA's battery setting can be taken back. Android's own class, also on One UI.
        "HighPowerApplicationsActivity" to SpecialAccess.BATTERY,
    )

    private val SPECIAL_ACCESS_WORDS: Map<SpecialAccess, List<String>> = mapOf(
        // Arabic here is Google's own, taken from platform/packages/apps/Settings `values-ar` on the branches
        // android12-release to android16-release, plus the One UI 8.0 strings from Antigravity's Flip4 dump of
        // 15 Nov (quoted from the raw `uiautomator` XML), all folded with `normalize()`. A phrase that could not be
        // sourced from either was **removed** rather than guessed: five invented ones went wrong exactly that way.
        SpecialAccess.OVERLAY to listOf(
            "display over other apps", "draw over other apps", "appear on top",
            // Flip4 (One UI 8.0): the Search Apps results' function description, which is what the row says while the
            // page title is replaced by "Search apps"
            "show things on top of other apps",
            // 12–15 title, the switch on 12–16 (the shorter form also covers the longer one), 16 title
            "اظهار فوق التطبيقات الاخرى",
            "بظهور التطبيق فوق التطبيقات الاخرى",
            "الظهور فوق التطبيقات الاخرى",
            // One UI 8.0 in ar-AE: its own title and the row's function description, quoted from the raw dump
            "الظهور في الاعلى",
            "عرض المحتويات فوق تطبيقات اخرى",
        ),
        SpecialAccess.USAGE to listOf(
            "usage access", "usage data access",
            // 16 renamed the page and its switch. The switch's own label is "Permit access to app usage data", which
            // contains this phrase, so it is not listed twice: a duplicate entry here would make its test row pass
            // even after the entry it claims to cover was removed. `every new English phrase is guarded` feeds the
            // longer label and shows it is matched by the shorter phrase.
            "app usage data",
            // Flip4 (One UI 8.0): the Search Apps results' function description
            "monitor which other apps you use",
            // 12–15 title, and the 16 title and switch
            "الوصول الى بيانات الاستخدام",
            "الوصول الى بيانات استخدام التطبيق",
            // One UI 8.0 in ar-AE: its title drops «إلى», and the row's function description
            "وصول بيانات الاستخدام",
            "بمراقبة التطبيقات الاخرى التي تستخدمها",
        ),
        SpecialAccess.NOTIFICATIONS to listOf(
            // 12–16 switch (Arabic Language Bureau, review of #817); folded
            "الوصول الى الاشعارات",
            "notification access",
            // 12–14 title carries an ampersand, 15 renamed it
            "device & app notifications", "notification read, reply & control",
        ),
        SpecialAccess.VPN to listOf(
            // Review of osra-security#29: bare "vpn" matched any Settings page where a third-party VPN app
            // scrolled into view, so only the management actions count, and each phrase names one.
            "always-on vpn", "forget vpn", "delete vpn", "vpn profile", "disconnect vpn",
            // The per-version management phrases, quoted verbatim from Google's `values-ar` (12 to 16) by the Arabic
            // Language Bureau and folded with `normalize()` — which is why "VPN" reads "vpn" and the tanween is gone.
            // Always-on (12, 13, 14–16, and the short form), forget (12–14, 15–16), profile (12–14, 15–16), and
            // stay-connected (all). Two keep the closing bracket the quoted string carries.
            "شبكة vpn قيد التشغيل دائما",
            "vpn) قيد التشغيل دائما",
            "vpn) دائمة التفعيل",
            "نسيان شبكة vpn",
            "نسيان الشبكة الافتراضية الخاصة",
            "ملف شبكة vpn",
            "ملف الشبكة الافتراضية الخاصة",
            "متابعة الاتصال بشبكة vpn في جميع الاوقات",
            // Flip4 (One UI 8.0): the gear page is `SubSettings`, so it is matched by words. Its English switch and
            // its ar-AE switch and delete row, quoted from the raw dump
            "block connections without vpn",
            "تشغيل vpn دائما",
            "حظر الاتصالات من دون vpn",
            "حذف ملف تعريف vpn",
        ),
    )

    /** The permission *management* pages. Never the runtime prompt — see NEVER_CLASSES. */
    private val PERMISSION_MANAGEMENT_CLASSES = setOf(
        "ManagePermissionsActivity",
        "AppPermissionsActivity",
        "PermissionDetailsActivity",
    )

    /**
     * osra-security#29 and osra-security#30: the pages that change the agent's own permissions are protection
     * screens too. They do not read as "app info" — one carries a switch, the other per-permission rows — and
     * without them the permission can be changed with no PIN, which is the same loss of protection by another
     * route. Guarded only when the screen names the agent, like every other class here: the same pages exist for
     * every app on the phone. The reproduction and the exact navigation stay in the private reports.
     */
    private val PROTECTION_SETTINGS_CLASSES = setOf(
        // Our service's accessibility detail page: AOSP, Google and Samsung wording of the same page.
        "AccessibilityDetails",
        "AccessibilityServiceDetails",
        "SecAccessibilityDetailsActivity",
    )

    /**
     * osra-security#6 item 3: the screens that create a second space on the phone — Samsung Dual Messenger's
     * app list (which clones an app into the clone profile) and Secure Folder's setup. Package **and** class,
     * both from the Flip4 capture (`topResumedActivity`, One UI, SDK 36). They never name the agent, so this
     * is the one place the class alone decides; the package pins it to the one system app that hosts it.
     */
    internal val SPACE_SETUP_SCREENS = setOf(
        "com.samsung.android.da.daagent" to "DualAppActivity",
        "com.samsung.knox.securefolder" to "WelcomeActivity",
    )

    /** The simple name of a window class (`com.android.settings.DeviceAdminAdd` → `DeviceAdminAdd`, `Settings$X` → `X`). */
    internal fun simpleName(windowClass: String?): String? =
        windowClass?.substringAfterLast('.')?.substringAfterLast('$')?.takeIf { it.isNotEmpty() }

    /**
     * Folds text so one word list matches what different screens render: lowercase for Latin, and for
     * Arabic drops the short vowels, shadda and tatweel and writes every alef-with-hamza and the
     * hamza-on-waw as the bare letter. Applied to the screen and the lists alike.
     */
    internal fun normalize(s: String): String {
        val out = StringBuilder(s.length)
        for (ch in s.lowercase()) {
            when (ch) {
                in '\u064B'..'\u0652', '\u0640' -> Unit
                // Arabic Language Bureau, review of #817: direction marks are formatting, not text. Google's Arabic
                // strings that carry a Latin word begin with U+200F, and a mark inside a phrase would break
                // `contains`. Dropping the Cf marks removes the risk rather than relying on where they sit.
                '\u061C', '\u200E', '\u200F', in '\u202A'..'\u202E', in '\u2066'..'\u2069' -> Unit
                '\u0623', '\u0625', '\u0622' -> out.append('\u0627')
                '\u0624' -> out.append('\u0648')
                else -> out.append(ch)
            }
        }
        return out.toString()
    }

    /**
     * osra-security#7: whether a window of [packageName] can be a protection screen at all, so the guard's cover
     * reads the texts of only those windows.
     */
    fun mayHostProtectionScreen(packageName: String?): Boolean =
        packageName != null && (packageName in SYSTEM_PACKAGES || packageName == VPN_DIALOG_PACKAGE || SPACE_SETUP_SCREENS.any { it.first == packageName })

    /** Issue #1539: whether [packageName] is an Android PermissionController package in [SYSTEM_PACKAGES]. */
    internal fun isPermissionControllerPackage(packageName: String?): Boolean =
        packageName != null && packageName in SYSTEM_PACKAGES && packageName.contains("permissioncontroller")

    /**
     * Issue #1539: resolves the window class to classify without letting a stale `lastClassByPkg` entry
     * shadow the current `TYPE_WINDOW_STATE_CHANGED` event.
     *
     * On a state change for [foregroundPkg], the event's own non-blank class wins directly (so a runtime
     * prompt `GrantPermissionsActivity` cannot inherit a stale `ManagePermissionsActivity` left behind by
     * an earlier setup visit). On content changes or IME state changes (`eventPkg != foregroundPkg`),
     * falls back to [cachedClassForForeground].
     */
    internal fun resolveWindowClass(
        foregroundPkg: String?,
        isWindowStateChanged: Boolean,
        eventPkg: String?,
        eventClass: String?,
        cachedClassForForeground: String?,
    ): String? {
        if (foregroundPkg == null) return null
        if (isWindowStateChanged && eventPkg == foregroundPkg && !eventClass.isNullOrBlank()) {
            return eventClass
        }
        return cachedClassForForeground
    }

    /**
     * Issue #1539: returning to OSRA or entering any non-PermissionController foreground app ends any
     * earlier PermissionController visit, so a setup-time management class cannot linger in
     * `lastClassByPkg` and poison a later `GrantPermissionsActivity` or `TYPE_WINDOWS_CHANGED` check.
     */
    internal fun shouldClearPermissionControllerClass(foregroundPkg: String?): Boolean =
        foregroundPkg != null && !isPermissionControllerPackage(foregroundPkg)

    /**
     * Issue #1539: an active "OSRA asked" permission-prompt window survives only while the foreground is
     * OSRA or PermissionController. Navigating away (Home, Recents, Settings, another app) ends it at
     * once so a child who abandons the prompt and visits App permissions still hits the PIN gate.
     */
    internal fun shouldEndOwnPermissionPrompt(foregroundPkg: String?, ownPackage: String): Boolean =
        foregroundPkg != null && foregroundPkg != ownPackage && !isPermissionControllerPackage(foregroundPkg)

    /**
     * Closing-window transition guard (#1206 7607083461): refuses to classify a foreign package's
     * accessibility root under a closing system package (for example, a destroyed `com.android.settings`
     * `UsbDetailsActivity` handing focus to `com.android.vending` or the launcher).
     *
     * Allows null/blank [rootPackage] only when the framework omitted the package name on the node; any
     * explicit mismatch (`rootPackage != expectedPackage`) returns false.
     */
    internal fun shouldClassifyWindowRoot(expectedPackage: String?, rootPackage: String?): Boolean {
        if (expectedPackage.isNullOrBlank()) return false
        if (rootPackage.isNullOrBlank()) return true
        return rootPackage == expectedPackage
    }

    /**
     * Formats a single zero-PII diagnostic log line for every guard decision (#1206 7607083461).
     * Records ONLY symbolic identifiers (`screen`, `pkg`, `rootPkg`, `windowClass`, `ruleKind`, `rule`,
     * `wordList`) — never raw screen text.
     */
    fun formatGuardDecisionLog(
        classification: TamperClassification,
        packageName: String?,
        rootPackageName: String?,
        windowClass: String?,
        source: String = "active",
    ): String {
        val pkg = packageName?.takeIf { it.isNotBlank() } ?: "none"
        val rootPkg = rootPackageName?.takeIf { it.isNotBlank() } ?: "none"
        val cls = simpleName(windowClass) ?: "none"
        val words = classification.wordList ?: "none"
        return "guard_decision source=$source screen=${classification.screen.name} pkg=$pkg rootPkg=$rootPkg windowClass=$cls ruleKind=${classification.ruleKind} rule=${classification.rule.name} wordList=$words"
    }

    /** Formats a zero-PII log line when a closing window's root already belongs to a different package. */
    fun formatGuardTransitionSkipLog(
        expectedPackage: String?,
        activeRootPackage: String?,
        windowClass: String?,
    ): String {
        val pkg = expectedPackage?.takeIf { it.isNotBlank() } ?: "none"
        val activePkg = activeRootPackage?.takeIf { it.isNotBlank() } ?: "none"
        val cls = simpleName(windowClass) ?: "none"
        return "guard_skip reason=root_pkg_mismatch pkg=$pkg activeRootPkg=$activePkg windowClass=$cls"
    }

    /**
     * Classifies a foreground window. [packageName] is the window's package; [texts] every visible
     * text/content-description on it, in any order; [agentLabel] the agent's launcher label
     * ("OSRA Child Agent"), [adminLabel] the device-admin label ("OSRA parental controls") and
     * [agentPackage] its package name — any of them naming the agent on the screen. [windowClass] is the
     * class of the window's last TYPE_WINDOW_STATE_CHANGED event, when it is known. [ourAdminActive] is whether
     * the agent's device admin is active right now: the admin sheet is a deactivation only then. While it is
     * inactive the same sheet is the activation the parent runs in setup, and it is never guarded.
     *
     * A screen still has to name the agent to count, whichever signal matched: the class alone would put
     * the guard in front of every app's admin sheet and every uninstall. The one exception is
     * [TamperScreen.SPACE_SETUP] (osra-security#6): creating a second space is a protection change whatever
     * app it is for, and the screen never names us.
     */
    fun classify(
        packageName: String?,
        texts: List<CharSequence?>,
        agentLabel: String,
        adminLabel: String,
        agentPackage: String,
        ourAdminActive: Boolean,
        windowClass: String? = null,
        agentServiceDescription: String = "",
        ourLocationActive: Boolean = false,
        ourSpecialAccess: Set<SpecialAccess> = emptySet(),
        filterProtectionActive: Boolean = false,
        ownVpnConsentPending: Boolean = false,
        ownPermissionPromptPending: Boolean = false,
        ownNoticeName: String = "",
        ownNoticeDescription: String = "",
        ownChannelNames: List<String> = emptyList(),
        windowTitle: CharSequence? = null,
        batteryList: BatteryListPage? = null,
        batteryPagesOpen: Boolean = false,
    ): TamperScreen = classifyWithReason(
        packageName = packageName,
        texts = texts,
        agentLabel = agentLabel,
        adminLabel = adminLabel,
        agentPackage = agentPackage,
        ourAdminActive = ourAdminActive,
        windowClass = windowClass,
        agentServiceDescription = agentServiceDescription,
        ourLocationActive = ourLocationActive,
        ourSpecialAccess = ourSpecialAccess,
        filterProtectionActive = filterProtectionActive,
        ownVpnConsentPending = ownVpnConsentPending,
        ownPermissionPromptPending = ownPermissionPromptPending,
        ownNoticeName = ownNoticeName,
        ownNoticeDescription = ownNoticeDescription,
        ownChannelNames = ownChannelNames,
        windowTitle = windowTitle,
        batteryList = batteryList,
        batteryPagesOpen = batteryPagesOpen,
    ).screen

    /**
     * Same decision table as [classify], returning a [TamperClassification] carrying the matched
     * [TamperMatchRule] and symbolic word-list identifier (never raw screen text) for zero-PII guard logs.
     */
    fun classifyWithReason(
        packageName: String?,
        texts: List<CharSequence?>,
        agentLabel: String,
        adminLabel: String,
        agentPackage: String,
        ourAdminActive: Boolean,
        windowClass: String? = null,
        /**
         * Fable's B2 on #813: the accessibility page shows **our own description text**, in the phone's
         * language, and no other app's does. It is the one signal that does not depend on a class name — which
         * matters because current Settings builds often host that page in a generic fragment host, and the
         * window event then carries the host's class.
         */
        agentServiceDescription: String = "",
        /** Whether the agent holds a location grant right now; the permission page is only ours to protect then. */
        ourLocationActive: Boolean = false,
        /**
         * Part 2 of osra-security#29: which special accesses we hold **right now**. A page for one we do not hold is
         * the parent granting it (onboarding does exactly that), so it is never a protection screen — the same shape
         * as [ourAdminActive] and [ourLocationActive].
         */
        ourSpecialAccess: Set<SpecialAccess> = emptySet(),
        filterProtectionActive: Boolean = false,
        ownVpnConsentPending: Boolean = false,
        ownPermissionPromptPending: Boolean = false,
        /** osra-security#219: our notice channel's name and description, and the names of all our channels, as Android prints them. */
        ownNoticeName: String = "",
        ownNoticeDescription: String = "",
        ownChannelNames: List<String> = emptyList(),
        windowTitle: CharSequence? = null,
        /** ADR-0098: what the phone itself says about its battery list. */
        batteryList: BatteryListPage? = null,
        /** The parent is in the battery way out after the PIN: see `BatteryWayOut.pagesOpen`. */
        batteryPagesOpen: Boolean = false,
    ): TamperClassification {
        val none = TamperClassification(TamperScreen.NONE)
        if (packageName == VPN_DIALOG_PACKAGE) {
            if (!filterProtectionActive) return none
            val dialogText = texts.filterNotNull().map { normalize(it.toString()) }
            val label = normalize(agentLabel)
            val mentionsAgent = label.isNotEmpty() && dialogText.any { it.contains(label) }
            val managesFilter = simpleName(windowClass) == "ManageDialog" && mentionsAgent
            val confirmByClass = simpleName(windowClass) == "ConfirmDialog"
            val confirmByTitle = dialogText.any { it in VPN_CONSENT_TITLES }
            val requestsConsent = confirmByClass || confirmByTitle
            return when {
                managesFilter && dialogText.any { it in VPN_DISCONNECT_ACTIONS } ->
                    TamperClassification(
                        TamperScreen.VPN_CONSENT,
                        TamperMatchRule.VPN_DISCONNECT_WORDS,
                        "VPN_DISCONNECT_ACTIONS",
                    )
                requestsConsent && !(ownVpnConsentPending && (dialogText.isEmpty() || mentionsAgent)) ->
                    if (confirmByClass) {
                        TamperClassification(TamperScreen.VPN_CONSENT, TamperMatchRule.VPN_CONSENT_CLASS)
                    } else {
                        TamperClassification(
                            TamperScreen.VPN_CONSENT,
                            TamperMatchRule.VPN_CONSENT_TITLE_WORDS,
                            "VPN_CONSENT_TITLES",
                        )
                    }
                else -> none
            }
        }
        if (packageName != null && (packageName to simpleName(windowClass)) in SPACE_SETUP_SCREENS) {
            return TamperClassification(TamperScreen.SPACE_SETUP, TamperMatchRule.SPACE_SETUP_CLASS)
        }
        if (packageName == null || packageName !in SYSTEM_PACKAGES) return none
        // ADR-0098: only these two pages, and only by the phone's own answer.
        if (batteryPagesOpen && packageName == "com.android.settings" &&
            isBatteryPageOfWayOut(windowClass, windowTitle, texts, batteryList, listOf(agentLabel, adminLabel, agentPackage))
        ) return none
        // ADR-0098: the battery list counts with every app on it. OSRA may stand further down, or under another name.
        if (packageName == "com.android.settings" && SpecialAccess.BATTERY in ourSpecialAccess &&
            SPECIAL_ACCESS_CLASSES[simpleName(windowClass)] == SpecialAccess.BATTERY
        ) return TamperClassification(TamperScreen.SPECIAL_ACCESS, TamperMatchRule.CLASS_SPECIAL_ACCESS)
        if (packageName == "com.android.settings" && SpecialAccess.BATTERY in ourSpecialAccess &&
            batteryList?.isShown(windowClass, windowTitle) == true
        ) return TamperClassification(TamperScreen.SPECIAL_ACCESS, TamperMatchRule.WORDS_SPECIAL_ACCESS, "BATTERY_LIST_PAGE")
        val lower = texts.filterNotNull().map { normalize(it.toString()) }
        if (lower.isEmpty()) return none
        val joinedAll = lower.joinToString(" | ")
        if (packageName == "com.android.settings") {
            if (PRIVATE_DNS_WORDS.any { joinedAll.contains(normalize(it)) } &&
                PRIVATE_DNS_FIELDS.any { joinedAll.contains(normalize(it)) }
            ) {
                return TamperClassification(
                    TamperScreen.PRIVATE_DNS,
                    TamperMatchRule.PRIVATE_DNS_WORDS,
                    "PRIVATE_DNS_WORDS+PRIVATE_DNS_FIELDS",
                )
            }
        }
        val names = listOf(agentLabel, adminLabel, agentPackage).map { normalize(it) }.filter { it.isNotEmpty() }
        val namesUs = lower.any { t -> names.any { t.contains(it) } }
        if (!namesUs) return none

        // Antigravity's R1 on #813: NEVER_CLASSES is checked here, before every protection rule below, so the
        // accessibility list, the settings hub and the runtime prompt cannot be caught by the description text or
        // by the permission-management branch further down.
        if (simpleName(windowClass) in NEVER_CLASSES) return none

        // Issue #1539: an OSRA-launched runtime permission prompt (comms, notifications, location, camera)
        // never gates or alerts while its launcher result is pending. Scoped strictly to non-management
        // PermissionController windows — PermissionController management pages (ManagePermissionsActivity,
        // AppPermissionsActivity, PermissionDetailsActivity) keep their normal `ourLocationActive` gate
        // below, and Settings, Uninstall, Device Admin, Special Access, VPN Consent, and Space Setup are
        // never exempt.
        if (ownPermissionPromptPending &&
            isPermissionControllerPackage(packageName) &&
            simpleName(windowClass) !in PERMISSION_MANAGEMENT_CLASSES
        ) {
            return none
        }

        // Fable's B2 on #813: our own accessibility description is proof that this is *our* service page, whatever
        // the host activity is called, and it is a Settings screen by then.
        if (packageName == "com.android.settings") {
            val description = normalize(agentServiceDescription).takeIf { it.length >= 24 }
            if (description != null && joinedAll.contains(description)) {
                return TamperClassification(
                    TamperScreen.PROTECTION_SETTINGS,
                    TamperMatchRule.SERVICE_DESCRIPTION_TEXT,
                    "SERVICE_DESCRIPTION",
                )
            }
        }
        // Fable's B2, second half, corrected by Antigravity's B2: PermissionController also hosts the runtime
        // permission prompt, and the management pages are opened by onboarding itself when the parent grants
        // background location. So this is **not** the whole package — it is the management classes, and the
        // runtime dialog is never a screen (NEVER_CLASSES).
        if (packageName.contains("permissioncontroller") && simpleName(windowClass) in PERMISSION_MANAGEMENT_CLASSES) {
            // Antigravity's R2 on #813: onboarding opens this very page to grant background location, after the
            // parent has set the PIN. With no location grant yet there is nothing to protect, and gating it blocks
            // the parent's own setup; the same shape as ADMIN_CLASSES above, which only counts while our admin is on.
            return if (ourLocationActive) {
                TamperClassification(TamperScreen.PROTECTION_SETTINGS, TamperMatchRule.PERMISSION_MANAGEMENT_CLASS)
            } else {
                none
            }
        }

        when (simpleName(windowClass)) {
            in NEVER_CLASSES -> return none
            in ADMIN_CLASSES -> return if (ourAdminActive) {
                TamperClassification(TamperScreen.DEACTIVATE_ADMIN, TamperMatchRule.CLASS_ADMIN)
            } else {
                none
            }
            in UNINSTALL_CLASSES -> return TamperClassification(TamperScreen.UNINSTALL, TamperMatchRule.CLASS_UNINSTALL)
            in APP_INFO_CLASSES -> return TamperClassification(TamperScreen.APP_INFO, TamperMatchRule.CLASS_APP_INFO)
            in PROTECTION_SETTINGS_CLASSES -> return TamperClassification(
                TamperScreen.PROTECTION_SETTINGS,
                TamperMatchRule.CLASS_PROTECTION_SETTINGS,
            )
        }

        // Part 2 runs **after** the class match (Antigravity's item 4): OSRA's App Info screen carries a "Display over
        // other apps" summary row, so a word-first check reclassified it from APP_INFO to SPECIAL_ACCESS. A screen
        // identified by its class keeps that identity; only the fragment-hosted pages fall through to here.
        if (packageName == "com.android.settings") {
            // Antigravity's Flip4 pass: the access pages themselves are identified by class, so the Search bar (which
            // replaces the page title) cannot hide them. Held → protected; not held → this is the parent granting it.
            val byClass = simpleName(windowClass)?.let { SPECIAL_ACCESS_CLASSES[it] }
            if (byClass != null) {
                return if (byClass in ourSpecialAccess) {
                    TamperClassification(TamperScreen.SPECIAL_ACCESS, TamperMatchRule.CLASS_SPECIAL_ACCESS)
                } else {
                    none
                }
            }
            if (SpecialAccess.OWN_NOTICES in ourSpecialAccess &&
                isOwnNoticePage(lower, names, normalize(ownNoticeName), normalize(ownNoticeDescription), ownChannelNames.map { normalize(it) })
            ) {
                return TamperClassification(TamperScreen.SPECIAL_ACCESS, TamperMatchRule.WORDS_SPECIAL_ACCESS, "OWN_NOTICE_TEXTS")
            }
            // ADR-0098: the page on which only OSRA's own battery use is set. It takes the same setting back as the list.
            if (SpecialAccess.BATTERY in ourSpecialAccess && batteryList?.isOneAppsPage(texts) == true) {
                return TamperClassification(TamperScreen.SPECIAL_ACCESS, TamperMatchRule.WORDS_SPECIAL_ACCESS, "BATTERY_PAGE_OF_ONE_APP")
            }
            val matchedSpecial = SPECIAL_ACCESS_WORDS.entries.firstOrNull { (access, words) ->
                access in ourSpecialAccess && words.any { joinedAll.contains(normalize(it)) }
            }
            if (matchedSpecial != null) {
                return TamperClassification(
                    TamperScreen.SPECIAL_ACCESS,
                    TamperMatchRule.WORDS_SPECIAL_ACCESS,
                    "SPECIAL_ACCESS_WORDS.${matchedSpecial.key.name}",
                )
            }
        }

        val joined = joinedAll
        fun anyOf(words: List<String>) = words.any { joined.contains(normalize(it)) }
        val mentionsAdmin = anyOf(ADMIN_WORDS)
        return when {
            // Nothing to deactivate while our admin is inactive: an activation sheet that says "disable" in its
            // list of powers is not a tamper screen.
            mentionsAdmin && anyOf(DEACTIVATE_VERBS) -> if (ourAdminActive) {
                TamperClassification(
                    TamperScreen.DEACTIVATE_ADMIN,
                    TamperMatchRule.WORDS_ADMIN_DEACTIVATE,
                    "ADMIN_WORDS+DEACTIVATE_VERBS",
                )
            } else {
                none
            }
            anyOf(UNINSTALL_VERBS) && !anyOf(FORCE_STOP_VERBS) ->
                TamperClassification(TamperScreen.UNINSTALL, TamperMatchRule.WORDS_UNINSTALL, "UNINSTALL_VERBS")
            anyOf(APP_INFO_VERBS) ->
                TamperClassification(TamperScreen.APP_INFO, TamperMatchRule.WORDS_APP_INFO, "APP_INFO_VERBS")
            else -> none
        }
    }

    private fun isBatteryPageOfWayOut(
        windowClass: String?,
        windowTitle: CharSequence?,
        texts: List<CharSequence?>,
        batteryList: BatteryListPage?,
        ourNames: List<String>,
    ): Boolean {
        val type = simpleName(windowClass)
        if (type in ADMIN_CLASSES || type in UNINSTALL_CLASSES || type in APP_INFO_CLASSES || type in PROTECTION_SETTINGS_CLASSES) return false
        if (type?.let { SPECIAL_ACCESS_CLASSES[it] } == SpecialAccess.BATTERY || batteryList?.isShown(windowClass, windowTitle) == true) return true
        val names = ourNames.map { normalize(it) }.filter { it.isNotEmpty() }
        return batteryList?.isOneAppsPage(texts) == true &&
            texts.filterNotNull().any { text -> normalize(text.toString()).let { shown -> names.any { it in shown } } }
    }

    /**
     * osra-security#219: both pages print the name of our notice channel, which is a phrase of our own. Its
     * description and two other channel names are the fallback when that row is out of sight. None of this depends on
     * the class or the language. One other name is not enough, because it can be an ordinary word.
     */
    private fun isOwnNoticePage(
        texts: List<String>,
        appNames: List<String>,
        noticeName: String,
        description: String,
        channelNames: List<String>,
    ): Boolean {
        if (noticeName.isNotEmpty() && noticeName !in appNames && noticeName in texts) return true
        if (description.length >= 24 && texts.any { it.contains(description) }) return true
        return channelNames.filter { it.isNotEmpty() && it !in appNames }.distinct().count { it in texts } >= 2
    }

    /**
     * Whether the guard should step in for [screen]. It never intervenes inside a parent-granted
     * grace window (the parent just entered the PIN, [graceUntilMs] in the future) and never when no
     * PIN exists yet — before a PIN is set there is nothing to verify against and locking a family out
     * of Settings would be worse than the tamper.
     */
    fun shouldGuard(screen: TamperScreen, pinConfigured: Boolean, graceUntilMs: Long, nowMs: Long): Boolean =
        screen != TamperScreen.NONE && pinConfigured && nowMs >= graceUntilMs

    /**
     * Three-way PIN status variant: keeps the guard armed on BOTH
     * [ParentPinStatus.SET] and [ParentPinStatus.UNVERIFIABLE], standing down ONLY on
     * [ParentPinStatus.CONFIRMED_ABSENT] (or inside an active parent-granted grace window).
     */
    fun shouldGuard(screen: TamperScreen, pinStatus: ParentPinStatus, graceUntilMs: Long, nowMs: Long): Boolean =
        shouldGuard(screen, pinStatus.guardsArmed, graceUntilMs, nowMs)

    /** Length of the window during which a verified PIN lets the parent finish what they opened. */
    const val GRACE_MS: Long = 2 * 60 * 1000
}
