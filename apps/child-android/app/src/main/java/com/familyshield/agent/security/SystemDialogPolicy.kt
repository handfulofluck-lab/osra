package com.familyshield.agent.security

/**
 * #741 AO02 / osra-security#161: policy for SystemUI dialogs (`SystemUIDialog`) appearing over
 * `LockActivity` when the notification shade panel marker (`com.android.systemui:id/notification_panel`)
 * is confirmed absent.
 *
 * Rules:
 * 1. Never expand the notification panel behind a non-panel dialog (enforced separately by
 *    [ShadePolicy.shouldResyncShade] requiring `hasPanelMarker == true`).
 * 2. Fail closed ([Action.NONE]) whenever the panel-marker scan is truncated or unreadable
 *    ([PanelScanState.UNKNOWN]), whenever the panel is present ([PanelScanState.PRESENT]),
 *    or whenever the focused SystemUI window class is missing/blank.
 * 3. Never touch volume, power menu, biometric, or keyguard windows — checked BOTH by
 *    [EXCLUDED_SYSTEM_UI_CLASSES] AND directly in the focused window's own view IDs and node
 *    class names ([isPowerMenuInWindow]) so a missing or stale window class cannot close a
 *    power menu holding the device emergency button.
 * 4. Never close or send Home over SOS, Ring, an active call, keyguard, or the PIN gate.
 * 5. Recognize battery / Battery Saver dialogs without relying on localized title text:
 *    either explicit battery resource IDs OR an AlertDialog structure (`alertTitle`/`message`/
 *    `button1`/`button2`) without connectivity/done IDs while the device is in low-battery or
 *    Battery Saver state ([Snapshot.batteryLowOrPowerSave]). Over Lock these wait without Home
 *    ([Action.WAIT_BATTERY_DIALOG]); any Settings screen opened by tapping a dialog button is
 *    covered by `LockActivity` via lock enforcement.
 * 6. Wi-Fi / mobile-data (`InternetDialog`) and any other unrecognized SystemUI dialog over Lock
 *    must be closed: prefer a reviewed non-Home close button ([SAFE_DISMISS_BUTTON_IDS] ->
 *    [Action.CLICK_SAFE_DISMISS]), falling back to at most [MAX_DIALOG_HOME_CLOSES] bounded Home
 *    dismissal ([Action.CLOSE_VIA_HOME]) only when the Home fallback build switch is enabled.
 */
object SystemDialogPolicy {

    enum class PanelScanState {
        PRESENT,
        ABSENT,
        UNKNOWN,
    }

    enum class Action {
        NONE,
        WAIT_BATTERY_DIALOG,
        CLICK_SAFE_DISMISS,
        CLOSE_VIA_HOME,
    }

    const val MAX_DIALOG_SCAN_NODES = 40
    const val MAX_DIALOG_HOME_CLOSES = 1
    const val DIALOG_CHECK_DELAY_MS = 150L
    const val LOW_BATTERY_THRESHOLD_PCT = 20

    /** Same excluded SystemUI non-shade classes as [ShadePolicy]: never close these over Lock. */
    private val EXCLUDED_SYSTEM_UI_CLASSES = listOf(
        "volumedialog",
        "globalactions",
        "actionsdialog",
        "biometric",
        "keyguard",
    )

    /**
     * Resource-ID tokens that identify the Android power / global-actions menu directly inside
     * the focused window, independent of language and independent of cached event class names.
     */
    private val POWER_MENU_ID_TOKENS = listOf(
        "global_actions",
        "power_menu",
        "power_off",
        "shutdown",
        "restart",
        "reboot",
        "emergency",
        "lockdown",
    )

    private val POWER_MENU_CLASS_TOKENS = listOf(
        "globalactions",
        "powermenu",
    )

    /**
     * Reviewed safe close-button resource IDs on AOSP SystemUI dialogs that dismiss the dialog
     * cleanly without toggling connectivity or opening Settings.
     */
    val SAFE_DISMISS_BUTTON_IDS: Set<String> = setOf(
        "com.android.systemui:id/done_button",
    )

    /**
     * Resource IDs that identify connectivity / Internet dialogs (`InternetDialog`); a dialog
     * containing any of these can never be classified as a passive battery prompt.
     */
    private val CONNECTIVITY_DIALOG_IDS: Set<String> = setOf(
        "com.android.systemui:id/internet_connectivity_dialog",
        "com.android.systemui:id/wifi_toggle",
        "com.android.systemui:id/mobile_network_layout",
        "com.android.systemui:id/turn_on_wifi_layout",
        "com.android.systemui:id/see_more_layout",
        "com.android.systemui:id/done_button",
    )

    private val BATTERY_ID_TOKENS = listOf(
        "battery_saver",
        "extreme_battery",
        "power_saver",
        "battery_warning",
        "low_battery",
    )

    private val ALERT_DIALOG_STRUCTURE_IDS: Set<String> = setOf(
        "android:id/alertTitle",
        "android:id/message",
        "android:id/button1",
        "android:id/button2",
        "android:id/button3",
    )

    data class Snapshot(
        val focusedPackage: String?,
        val focusedIsSystemType: Boolean?,
        val focusedWindowClass: String?,
        val panelScan: PanelScanState,
        val safeDismissButtonPresent: Boolean,
        val viewIds: Set<String>,
        val nodeClassNames: Set<String> = emptySet(),
        val batteryLowOrPowerSave: Boolean = false,
        val locked: Boolean,
        val lockShowing: Boolean,
        val keyguardLocked: Boolean,
        val sosShowing: Boolean,
        val inCall: Boolean,
        val pinGateShowing: Boolean,
        val alarmRinging: Boolean,
        val homeFallbackBuildEnabled: Boolean,
        val dialogHomeClosesDone: Int,
    )

    fun isSafeDismissButton(viewIdResourceName: String?): Boolean =
        viewIdResourceName != null && viewIdResourceName in SAFE_DISMISS_BUTTON_IDS

    fun isExcludedSystemUiClass(className: String?): Boolean {
        val lower = className?.trim()?.lowercase().orEmpty()
        if (lower.isEmpty()) return false
        return EXCLUDED_SYSTEM_UI_CLASSES.any { lower.contains(it) }
    }

    /**
     * Recognizes the power / global-actions menu directly from the live window's own view IDs
     * and node class names, independent of language and even when `lastClassByPkg` is stale.
     */
    fun isPowerMenuInWindow(viewIds: Set<String>, nodeClassNames: Set<String>): Boolean {
        if (viewIds.any { id ->
                val lower = id.lowercase()
                POWER_MENU_ID_TOKENS.any { token -> lower.contains(token) }
            }
        ) {
            return true
        }
        return nodeClassNames.any { cls ->
            val lower = cls.lowercase()
            POWER_MENU_CLASS_TOKENS.any { token -> lower.contains(token) }
        }
    }

    /**
     * Language-independent battery / Battery Saver dialog recognition.
     *
     * Never relies on localized title strings (works identically in Arabic, Urdu, Turkish,
     * Indonesian, Malay, French, English, or any other locale). Connectivity dialogs are always
     * rejected first so a Wi-Fi / Internet dialog over low battery still closes.
     */
    fun isBatteryDialog(
        viewIds: Set<String>,
        batteryLowOrPowerSave: Boolean,
    ): Boolean {
        if (viewIds.any { it in CONNECTIVITY_DIALOG_IDS }) return false
        if (viewIds.any { id -> BATTERY_ID_TOKENS.any { token -> id.lowercase().contains(token) } }) {
            return true
        }
        if (batteryLowOrPowerSave && viewIds.any { it in ALERT_DIALOG_STRUCTURE_IDS }) {
            return true
        }
        return false
    }

    fun decide(snapshot: Snapshot): Action {
        if (!snapshot.locked || !snapshot.lockShowing) return Action.NONE
        if (snapshot.keyguardLocked || snapshot.sosShowing || snapshot.inCall ||
            snapshot.pinGateShowing || snapshot.alarmRinging
        ) {
            return Action.NONE
        }
        if (snapshot.focusedPackage != ShadePolicy.SHADE_PACKAGE) return Action.NONE
        if (snapshot.focusedIsSystemType != true) return Action.NONE
        // Fail closed when panel-marker scan is truncated/unreadable (UNKNOWN) or panel is open (PRESENT).
        if (snapshot.panelScan != PanelScanState.ABSENT) return Action.NONE
        // Never touch an excluded SystemUI window class (volume, power menu, biometric, keyguard).
        val windowClass = snapshot.focusedWindowClass?.trim().orEmpty()
        if (isExcludedSystemUiClass(windowClass)) return Action.NONE
        // Recognize power menu directly from the window itself even if cached windowClass is missing/stale.
        if (isPowerMenuInWindow(snapshot.viewIds, snapshot.nodeClassNames)) return Action.NONE
        if (isBatteryDialog(snapshot.viewIds, snapshot.batteryLowOrPowerSave)) {
            return Action.WAIT_BATTERY_DIALOG
        }
        // Positively identified reviewed close button (e.g. InternetDialog done_button): safe
        // non-Home click even when a trampoline Activity (Settings.Panel) cleared cached class.
        if (snapshot.safeDismissButtonPresent) {
            return Action.CLICK_SAFE_DISMISS
        }
        // Fail closed before any Home fallback when the focused SystemUI window class name is missing/blank.
        if (windowClass.isEmpty()) return Action.NONE
        if (snapshot.homeFallbackBuildEnabled && snapshot.dialogHomeClosesDone < MAX_DIALOG_HOME_CLOSES) {
            return Action.CLOSE_VIA_HOME
        }
        return Action.NONE
    }
}
