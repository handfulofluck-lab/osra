package com.familyshield.agent.security

/**
 * #1530 (Ahmed, Redmi, child 1517): an uninstall started from the **home screen** never reaches a system window on
 * Xiaomi, so the protection guard never sees it.
 *
 * On the Flip4 (One UI) and on stock Android the launcher's "Uninstall" hands off to the package installer's
 * `UninstallerActivity`, which [TamperScreenPolicy] classifies as [TamperScreen.UNINSTALL] and the PIN gate covers.
 * MIUI / HyperOS's launcher (`com.miui.home`) holds the privileged delete permission and calls the package manager
 * itself (`PKMSImpl: Allowed silently uninstall from callinguid` in the readback, osra-security#78 7436018591). Device
 * admin refuses the delete (`DELETE_FAILED_DEVICE_POLICY_MANAGER`), so protection holds, but no window in a
 * [TamperScreenPolicy.SYSTEM_PACKAGES] package ever opens: no PIN gate and no parent alert. Several other makers ship
 * launchers that delete the same way (ColorOS / realme / OnePlus, Funtouch / OriginOS, EMUI / MagicOS, XOS / HiOS).
 *
 * The launcher's own surfaces are therefore watched, with two signals that both have to name **us**:
 * 1. **The launcher's confirmation dialog** ([classifyWindow]): one text that holds both our label and an uninstall
 *    verb ("Uninstall “OSRA”?"), or, in a window whose class is a dialog, our label beside an uninstall verb.
 * 2. **The tap itself** ([LauncherUninstallTracker]): a long-press on our icon (`TYPE_VIEW_LONG_CLICKED`, whose text is
 *    the icon label) followed within [LONG_PRESS_WINDOW_MS] by a tap on a menu item that reads as "Uninstall"
 *    (`TYPE_VIEW_CLICKED`). This covers a launcher that deletes with no dialog at all.
 *
 * The home screen alone is never a tamper screen: it shows our icon label and, while any icon is dragged, an
 * "Uninstall" drop target as **separate** texts, which is why rule 1 needs the two in one text (or a dialog class).
 */
object LauncherUninstallPolicy {

    /**
     * Launchers of the makers in the target markets (top-50 handset list, permission-guides work of 4 Dec). Samsung,
     * Pixel and AOSP launchers are listed too: they open `UninstallerActivity`, so the window path already guards
     * them, and listing them costs nothing but covers a One UI or Pixel build that adds its own dialog.
     */
    val LAUNCHER_PACKAGES: Set<String> = setOf(
        // Xiaomi / Redmi / POCO (MIUI, HyperOS, POCO launcher)
        "com.miui.home",
        "com.mi.android.globallauncher",
        // OPPO / realme / OnePlus (ColorOS, realme UI, OxygenOS 12+)
        "com.oppo.launcher",
        "com.android.launcher",
        "net.oneplus.launcher",
        // vivo / iQOO
        "com.bbk.launcher2",
        // Huawei / Honor
        "com.huawei.android.launcher",
        "com.hihonor.android.launcher",
        // Tecno / Infinix / itel (Transsion)
        "com.transsion.XOSLauncher",
        "com.transsion.hilauncher",
        "com.transsion.itel.launcher",
        // Motorola, Nokia/HMD, Sony, Asus, Lenovo
        "com.motorola.launcher3",
        "com.sonymobile.home",
        "com.asus.launcher",
        "com.tblenovo.launcher",
        // Samsung, Google, AOSP
        "com.sec.android.app.launcher",
        "com.google.android.apps.nexuslauncher",
        "com.android.launcher3",
    )

    /** How long a long-press on our icon keeps a following "Uninstall" tap attributable to us. */
    const val LONG_PRESS_WINDOW_MS: Long = 15_000

    // Launcher menus and dialogs say "Uninstall" on every maker named above; some say "Delete" or "Remove" for an app.
    // Arabic: the verbs [TamperScreenPolicy] already folds, plus «حذف» (MIUI's Arabic launcher), written folded.
    private val UNINSTALL_VERBS = listOf(
        "uninstall", "delete app", "remove app",
        "الغاء تثبيت", "الغاء التثبيت", "ازالة التثبيت", "ازالة تثبيت", "حذف التطبيق",
    )

    /**
     * A menu item or button is only this verb (and maybe the app's name). Bare "Delete" / «حذف» stay: MIUI's home
     * screen labels its uninstall action that way. Bare "Remove" / «ازالة» do not: on One UI and Pixel launchers that
     * item only takes the shortcut off the home screen, so counting it would PIN-gate and alert on a harmless tap.
     * Known gap: both signals read EN + AR verbs only, so a launcher in another language is not detected (device
     * admin still refuses the uninstall itself).
     */
    private val MENU_ITEM_VERBS = UNINSTALL_VERBS + listOf("delete", "حذف")

    fun isLauncher(packageName: String?): Boolean = packageName != null && packageName in LAUNCHER_PACKAGES

    private fun names(agentLabels: List<String>): List<String> =
        agentLabels.map { TamperScreenPolicy.normalize(it).trim() }.filter { it.length >= 3 }

    private fun mentionsUs(text: String, labels: List<String>) = labels.any { text.contains(it) }

    /**
     * Signal 1: whether a launcher window is its "uninstall this app?" confirmation **for us**. [texts] are the
     * window's visible texts and content descriptions, [windowClass] its last state-change class when known.
     */
    fun classifyWindow(
        packageName: String?,
        texts: List<CharSequence?>,
        agentLabels: List<String>,
        windowClass: String? = null,
    ): TamperScreen {
        if (!isLauncher(packageName)) return TamperScreen.NONE
        val labels = names(agentLabels)
        if (labels.isEmpty()) return TamperScreen.NONE
        val folded = texts.filterNotNull().map { TamperScreenPolicy.normalize(it.toString()) }
        if (folded.isEmpty()) return TamperScreen.NONE
        fun hasVerb(t: String) = UNINSTALL_VERBS.any { t.contains(it) }
        // "Uninstall “OSRA”?" / «إلغاء تثبيت "OSRA"؟» in one text: the home screen never renders that.
        if (folded.any { hasVerb(it) && mentionsUs(it, labels) }) return TamperScreen.LAUNCHER_UNINSTALL
        // A dialog whose title is the app's name and whose button is "Uninstall".
        val isDialog = TamperScreenPolicy.simpleName(windowClass)?.contains("dialog", ignoreCase = true) == true
        if (isDialog && folded.any { mentionsUs(it, labels) } && folded.any { hasVerb(it) }) {
            return TamperScreen.LAUNCHER_UNINSTALL
        }
        return TamperScreen.NONE
    }

    /** Whether [text] (a tapped view's text or description) is a launcher menu's "Uninstall" item. */
    fun isUninstallItem(text: String?): Boolean {
        if (text.isNullOrBlank()) return false
        val t = TamperScreenPolicy.normalize(text).trim()
        // Short on purpose: a menu item, not a sentence that merely contains the word (a shortcut called "Remove ads").
        if (t.length > 40) return false
        return MENU_ITEM_VERBS.any { v -> t == v || t.startsWith("$v ") || t.startsWith("$v\"") || t.startsWith("$v“") }
    }

    /** Whether a long-pressed view's text or description is our launcher icon. */
    fun isOurIcon(text: String?, agentLabels: List<String>): Boolean {
        if (text.isNullOrBlank()) return false
        val t = TamperScreenPolicy.normalize(text).trim()
        val labels = names(agentLabels)
        // Icon labels may carry a badge count or "folder" suffix in their description; the label must start it.
        return labels.any { t == it || t.startsWith("$it ") || t.startsWith("$it,") }
    }
}

/**
 * Signal 2 of [LauncherUninstallPolicy]: remembers the last long-press on our icon per launcher and answers whether a
 * following tap is that icon's "Uninstall". Pure state, no Android types, so it is unit-tested on the JVM.
 */
class LauncherUninstallTracker(private val windowMs: Long = LauncherUninstallPolicy.LONG_PRESS_WINDOW_MS) {
    private var armedPackage: String? = null
    private var armedAtMs: Long = 0L

    /** A long-press in [packageName]. Arms only for our icon; a long-press on any other icon disarms. */
    fun onLongClick(packageName: String?, texts: List<CharSequence?>, agentLabels: List<String>, nowMs: Long) {
        if (!LauncherUninstallPolicy.isLauncher(packageName)) return
        if (texts.any { LauncherUninstallPolicy.isOurIcon(it?.toString(), agentLabels) }) {
            armedPackage = packageName
            armedAtMs = nowMs
        } else {
            disarm()
        }
    }

    /**
     * A tap in [packageName]. Returns [TamperScreen.LAUNCHER_UNINSTALL] when it is the "Uninstall" item within the
     * window after a long-press on our icon in the same launcher, and disarms either way once the window has passed.
     */
    fun onClick(packageName: String?, texts: List<CharSequence?>, nowMs: Long): TamperScreen {
        val armed = armedPackage ?: return TamperScreen.NONE
        if (nowMs - armedAtMs > windowMs || nowMs < armedAtMs) {
            disarm()
            return TamperScreen.NONE
        }
        if (packageName != armed) return TamperScreen.NONE
        if (texts.any { LauncherUninstallPolicy.isUninstallItem(it?.toString()) }) {
            disarm()
            return TamperScreen.LAUNCHER_UNINSTALL
        }
        return TamperScreen.NONE
    }

    fun disarm() {
        armedPackage = null
        armedAtMs = 0L
    }
}
