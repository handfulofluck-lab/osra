package com.familyshield.agent.security

/**
 * #741 AO02 / osra-security#161: policy for SystemUI dialogs (`SystemUIDialog`) appearing over
 * `LockActivity` when the notification shade panel marker (`com.android.systemui:id/notification_panel`)
 * is absent.
 *
 * Rules:
 * 1. Never expand the notification panel behind a non-panel dialog (enforced separately by
 *    [ShadePolicy.shouldResyncShade] requiring `hasPanelMarker == true`).
 * 2. Never touch volume, power menu, biometric, or keyguard windows ([EXCLUDED_SYSTEM_UI_CLASSES]).
 * 3. Never close or send Home over SOS, Ring, an active call, keyguard, or the PIN gate.
 * 4. Recognized battery / Battery Saver dialogs over Lock wait without Home ([Action.WAIT_BATTERY_DIALOG]);
 *    any Settings screen opened by tapping a dialog button is covered by `LockActivity` via lock enforcement.
 * 5. Wi-Fi / mobile-data (`InternetDialog`) and any unrecognized SystemUI dialog over Lock must be
 *    closed: prefer a reviewed non-Home close button ([SAFE_DISMISS_BUTTON_IDS] -> [Action.CLICK_SAFE_DISMISS]),
 *    falling back to at most [MAX_DIALOG_HOME_CLOSES] bounded Home dismissal ([Action.CLOSE_VIA_HOME])
 *    when the Home fallback switch is enabled.
 */
object SystemDialogPolicy {

    enum class Action {
        NONE,
        WAIT_BATTERY_DIALOG,
        CLICK_SAFE_DISMISS,
        CLOSE_VIA_HOME,
    }

    const val MAX_DIALOG_SCAN_NODES = 40
    const val MAX_DIALOG_HOME_CLOSES = 1
    const val DIALOG_CHECK_DELAY_MS = 150L

    /** Same excluded SystemUI non-shade classes as [ShadePolicy]: never close these over Lock. */
    private val EXCLUDED_SYSTEM_UI_CLASSES = listOf(
        "volumedialog",
        "globalactions",
        "actionsdialog",
        "biometric",
        "keyguard",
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
    )

    private val BATTERY_TITLE_TOKENS = listOf(
        "battery",
        "power saver",
    )

    data class Snapshot(
        val focusedPackage: String?,
        val focusedIsSystemType: Boolean?,
        val focusedWindowClass: String?,
        val focusedWindowTitle: String?,
        val hasPanelMarker: Boolean?,
        val safeDismissButtonPresent: Boolean,
        val viewIds: Set<String>,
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
        val lower = className?.lowercase() ?: return false
        return EXCLUDED_SYSTEM_UI_CLASSES.any { lower.contains(it) }
    }

    fun isBatteryDialog(windowTitle: String?, viewIds: Set<String>): Boolean {
        if (viewIds.any { it in CONNECTIVITY_DIALOG_IDS }) return false
        if (viewIds.any { id -> BATTERY_ID_TOKENS.any { token -> id.lowercase().contains(token) } }) {
            return true
        }
        val title = windowTitle?.lowercase()?.trim().orEmpty()
        return title.isNotEmpty() && BATTERY_TITLE_TOKENS.any { title.contains(it) }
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
        // Fail closed when panel-marker scan is unreadable (null) or when the panel IS open (true, handled by ShadePolicy).
        if (snapshot.hasPanelMarker != false) return Action.NONE
        if (isExcludedSystemUiClass(snapshot.focusedWindowClass)) return Action.NONE
        if (isBatteryDialog(snapshot.focusedWindowTitle, snapshot.viewIds)) {
            return Action.WAIT_BATTERY_DIALOG
        }
        if (snapshot.safeDismissButtonPresent) {
            return Action.CLICK_SAFE_DISMISS
        }
        if (snapshot.homeFallbackBuildEnabled && snapshot.dialogHomeClosesDone < MAX_DIALOG_HOME_CLOSES) {
            return Action.CLOSE_VIA_HOME
        }
        return Action.NONE
    }
}
