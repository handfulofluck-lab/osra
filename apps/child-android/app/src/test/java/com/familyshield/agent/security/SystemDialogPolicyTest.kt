package com.familyshield.agent.security

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Unit tests and source-wiring assertions for [SystemDialogPolicy] (#741 AO02 / osra-security#161).
 *
 * Mutants that break these tests:
 * - Dropping any veto (`sosShowing`, `alarmRinging`, `inCall`, `keyguardLocked`, `pinGateShowing`)
 *   breaks `allProtectedScreenVetoesReturnNone`.
 * - Treating a truncated or unreadable panel scan as `ABSENT` instead of `UNKNOWN` breaks
 *   `panelPresentOrUnknownFailsClosed` and the `scanTruncatedOrUnreadable` wiring check.
 * - Proceeding when `focusedWindowClass` is missing/blank breaks `missingOrBlankWindowClassFailsClosed`.
 * - Relying only on cached `focusedWindowClass` for the power menu breaks
 *   `powerMenuRecognizedInWindowEvenWithStaleWindowClass`.
 * - Relying on English title words for battery dialogs breaks `batteryDialogRecognizedWithoutTitleLanguage`.
 * - Allowing low-battery state to override `CONNECTIVITY_DIALOG_IDS` breaks
 *   `connectivityDialogClosesEvenUnderLowBattery`.
 * - Removing `SAFE_DISMISS_BUTTON_IDS` breaks `internetDialogUsesSafeNonHomeDismissEvenWhenHomeDisabled`.
 * - Removing the `MAX_DIALOG_HOME_CLOSES` cap breaks `unrecognizedSystemDialogClosesOnceViaHomeWhenEnabled`.
 */
class SystemDialogPolicyTest {

    private fun baseSnapshot(
        focusedPackage: String? = ShadePolicy.SHADE_PACKAGE,
        focusedIsSystemType: Boolean? = true,
        focusedWindowClass: String? = "com.android.systemui.statusbar.phone.SystemUIDialog",
        panelScan: SystemDialogPolicy.PanelScanState = SystemDialogPolicy.PanelScanState.ABSENT,
        safeDismissButtonPresent: Boolean = false,
        viewIds: Set<String> = emptySet(),
        nodeClassNames: Set<String> = emptySet(),
        batteryLowOrPowerSave: Boolean = false,
        locked: Boolean = true,
        lockShowing: Boolean = true,
        keyguardLocked: Boolean = false,
        sosShowing: Boolean = false,
        inCall: Boolean = false,
        pinGateShowing: Boolean = false,
        alarmRinging: Boolean = false,
        homeFallbackBuildEnabled: Boolean = true,
        dialogHomeClosesDone: Int = 0,
    ) = SystemDialogPolicy.Snapshot(
        focusedPackage = focusedPackage,
        focusedIsSystemType = focusedIsSystemType,
        focusedWindowClass = focusedWindowClass,
        panelScan = panelScan,
        safeDismissButtonPresent = safeDismissButtonPresent,
        viewIds = viewIds,
        nodeClassNames = nodeClassNames,
        batteryLowOrPowerSave = batteryLowOrPowerSave,
        locked = locked,
        lockShowing = lockShowing,
        keyguardLocked = keyguardLocked,
        sosShowing = sosShowing,
        inCall = inCall,
        pinGateShowing = pinGateShowing,
        alarmRinging = alarmRinging,
        homeFallbackBuildEnabled = homeFallbackBuildEnabled,
        dialogHomeClosesDone = dialogHomeClosesDone,
    )

    @Test
    fun batteryDialogRecognizedWithoutTitleLanguage() {
        // Explicit battery view ID waits without Home regardless of locale or battery level.
        assertEquals(
            SystemDialogPolicy.Action.WAIT_BATTERY_DIALOG,
            SystemDialogPolicy.decide(
                baseSnapshot(
                    viewIds = setOf("com.android.systemui:id/battery_saver_dialog", "android:id/button1"),
                    batteryLowOrPowerSave = false,
                ),
            ),
        )
        // Generic AlertDialog IDs (as in localized Arabic/Urdu/Turkish/etc. low-battery or Battery Saver
        // dialogs) wait without Home when device is in low battery or Battery Saver mode — no title check.
        assertEquals(
            SystemDialogPolicy.Action.WAIT_BATTERY_DIALOG,
            SystemDialogPolicy.decide(
                baseSnapshot(
                    viewIds = setOf("android:id/alertTitle", "android:id/button1", "android:id/button2"),
                    batteryLowOrPowerSave = true,
                ),
            ),
        )
        // When battery is NOT low and Battery Saver is NOT active, an unknown AlertDialog still closes.
        assertEquals(
            SystemDialogPolicy.Action.CLOSE_VIA_HOME,
            SystemDialogPolicy.decide(
                baseSnapshot(
                    viewIds = setOf("android:id/alertTitle", "android:id/button1"),
                    batteryLowOrPowerSave = false,
                    homeFallbackBuildEnabled = true,
                ),
            ),
        )
    }

    @Test
    fun arabicLocaleBatteryDialogWaitsWithoutHomeAndArabicWifiStillCloses() {
        val prevLocale = java.util.Locale.getDefault()
        java.util.Locale.setDefault(java.util.Locale("ar"))
        try {
            assertEquals(
                SystemDialogPolicy.Action.WAIT_BATTERY_DIALOG,
                SystemDialogPolicy.decide(
                    baseSnapshot(
                        viewIds = setOf("android:id/alertTitle", "android:id/message", "android:id/button1", "android:id/button2"),
                        batteryLowOrPowerSave = true,
                    ),
                ),
            )
            assertEquals(
                SystemDialogPolicy.Action.CLICK_SAFE_DISMISS,
                SystemDialogPolicy.decide(
                    baseSnapshot(
                        safeDismissButtonPresent = true,
                        batteryLowOrPowerSave = true,
                        viewIds = setOf(
                            "com.android.systemui:id/internet_connectivity_dialog",
                            "com.android.systemui:id/wifi_toggle",
                            "com.android.systemui:id/done_button",
                        ),
                    ),
                ),
            )
        } finally {
            java.util.Locale.setDefault(prevLocale)
        }
    }

    @Test
    fun internetDialogUsesSafeNonHomeDismissEvenWhenHomeDisabled() {
        val action = SystemDialogPolicy.decide(
            baseSnapshot(
                safeDismissButtonPresent = true,
                viewIds = setOf(
                    "com.android.systemui:id/internet_connectivity_dialog",
                    "com.android.systemui:id/wifi_toggle",
                    "com.android.systemui:id/done_button",
                ),
                homeFallbackBuildEnabled = false,
            ),
        )
        assertEquals(SystemDialogPolicy.Action.CLICK_SAFE_DISMISS, action)
    }

    @Test
    fun connectivityDialogClosesEvenUnderLowBattery() {
        assertFalse(
            SystemDialogPolicy.isBatteryDialog(
                viewIds = setOf("com.android.systemui:id/wifi_toggle", "android:id/alertTitle"),
                batteryLowOrPowerSave = true,
            ),
        )
        val action = SystemDialogPolicy.decide(
            baseSnapshot(
                safeDismissButtonPresent = true,
                batteryLowOrPowerSave = true,
                viewIds = setOf(
                    "com.android.systemui:id/wifi_toggle",
                    "com.android.systemui:id/done_button",
                    "android:id/alertTitle",
                ),
            ),
        )
        assertEquals(SystemDialogPolicy.Action.CLICK_SAFE_DISMISS, action)
    }

    @Test
    fun unrecognizedSystemDialogClosesOnceViaHomeWhenEnabled() {
        assertEquals(
            SystemDialogPolicy.Action.CLOSE_VIA_HOME,
            SystemDialogPolicy.decide(
                baseSnapshot(
                    safeDismissButtonPresent = false,
                    homeFallbackBuildEnabled = true,
                    dialogHomeClosesDone = 0,
                ),
            ),
        )
        assertEquals(
            SystemDialogPolicy.Action.NONE,
            SystemDialogPolicy.decide(
                baseSnapshot(
                    safeDismissButtonPresent = false,
                    homeFallbackBuildEnabled = true,
                    dialogHomeClosesDone = SystemDialogPolicy.MAX_DIALOG_HOME_CLOSES,
                ),
            ),
        )
        assertEquals(
            SystemDialogPolicy.Action.NONE,
            SystemDialogPolicy.decide(
                baseSnapshot(
                    safeDismissButtonPresent = false,
                    homeFallbackBuildEnabled = false,
                    dialogHomeClosesDone = 0,
                ),
            ),
        )
    }

    @Test
    fun allProtectedScreenVetoesReturnNone() {
        val internet = baseSnapshot(safeDismissButtonPresent = true)
        assertEquals(SystemDialogPolicy.Action.NONE, SystemDialogPolicy.decide(internet.copy(locked = false)))
        assertEquals(SystemDialogPolicy.Action.NONE, SystemDialogPolicy.decide(internet.copy(lockShowing = false)))
        assertEquals(SystemDialogPolicy.Action.NONE, SystemDialogPolicy.decide(internet.copy(keyguardLocked = true)))
        assertEquals(SystemDialogPolicy.Action.NONE, SystemDialogPolicy.decide(internet.copy(sosShowing = true)))
        assertEquals(SystemDialogPolicy.Action.NONE, SystemDialogPolicy.decide(internet.copy(inCall = true)))
        assertEquals(SystemDialogPolicy.Action.NONE, SystemDialogPolicy.decide(internet.copy(pinGateShowing = true)))
        assertEquals(SystemDialogPolicy.Action.NONE, SystemDialogPolicy.decide(internet.copy(alarmRinging = true)))
    }

    @Test
    fun panelPresentOrUnknownFailsClosed() {
        assertEquals(
            SystemDialogPolicy.Action.NONE,
            SystemDialogPolicy.decide(
                baseSnapshot(panelScan = SystemDialogPolicy.PanelScanState.PRESENT, safeDismissButtonPresent = true),
            ),
        )
        assertEquals(
            SystemDialogPolicy.Action.NONE,
            SystemDialogPolicy.decide(
                baseSnapshot(panelScan = SystemDialogPolicy.PanelScanState.UNKNOWN, safeDismissButtonPresent = true),
            ),
        )
        assertEquals(
            SystemDialogPolicy.Action.NONE,
            SystemDialogPolicy.decide(
                baseSnapshot(panelScan = SystemDialogPolicy.PanelScanState.UNKNOWN, safeDismissButtonPresent = false),
            ),
        )
        assertEquals(
            SystemDialogPolicy.Action.NONE,
            SystemDialogPolicy.decide(baseSnapshot(focusedIsSystemType = false, safeDismissButtonPresent = true)),
        )
        assertEquals(
            SystemDialogPolicy.Action.NONE,
            SystemDialogPolicy.decide(baseSnapshot(focusedIsSystemType = null, safeDismissButtonPresent = true)),
        )
        assertEquals(
            SystemDialogPolicy.Action.NONE,
            SystemDialogPolicy.decide(baseSnapshot(focusedPackage = "com.android.settings", safeDismissButtonPresent = true)),
        )
    }

    @Test
    fun missingOrBlankWindowClassNeverSendsHome() {
        // Without a positively identified safe close button, missing/blank window class MUST fail
        // closed to NONE and never send Home (protects power menu when event class is absent).
        assertEquals(
            SystemDialogPolicy.Action.NONE,
            SystemDialogPolicy.decide(baseSnapshot(focusedWindowClass = null, safeDismissButtonPresent = false)),
        )
        assertEquals(
            SystemDialogPolicy.Action.NONE,
            SystemDialogPolicy.decide(baseSnapshot(focusedWindowClass = "   ", safeDismissButtonPresent = false)),
        )
        // A positively identified InternetDialog exposing done_button (and no power-menu markers)
        // still uses the safe non-Home click even if a trampoline Activity cleared cached class.
        assertEquals(
            SystemDialogPolicy.Action.CLICK_SAFE_DISMISS,
            SystemDialogPolicy.decide(
                baseSnapshot(
                    focusedWindowClass = null,
                    safeDismissButtonPresent = true,
                    viewIds = setOf("com.android.systemui:id/wifi_toggle", "com.android.systemui:id/done_button"),
                ),
            ),
        )
    }

    @Test
    fun powerMenuRecognizedInWindowEvenWithStaleWindowClass() {
        // Stale non-excluded window class MUST still fail closed when the live window contains
        // global-actions / emergency / power-menu view IDs or node classes.
        for (id in listOf(
            "com.android.systemui:id/global_actions_container",
            "com.android.systemui:id/global_actions_grid_root",
            "com.android.systemui:id/emergency_button",
            "com.android.systemui:id/power_off",
            "com.android.systemui:id/restart",
            "com.android.systemui:id/lockdown",
        )) {
            assertTrue("expected power menu detected for $id", SystemDialogPolicy.isPowerMenuInWindow(setOf(id), emptySet()))
            assertEquals(
                SystemDialogPolicy.Action.NONE,
                SystemDialogPolicy.decide(
                    baseSnapshot(
                        focusedWindowClass = "com.android.systemui.statusbar.phone.SystemUIDialog",
                        viewIds = setOf(id),
                        homeFallbackBuildEnabled = true,
                    ),
                ),
            )
        }
        assertEquals(
            SystemDialogPolicy.Action.NONE,
            SystemDialogPolicy.decide(
                baseSnapshot(
                    focusedWindowClass = "android.widget.FrameLayout",
                    nodeClassNames = setOf("com.android.systemui.globalactions.GlobalActionsView"),
                    homeFallbackBuildEnabled = true,
                ),
            ),
        )
    }

    @Test
    fun excludedSystemUiClassesAreNeverClosed() {
        for (cls in listOf(
            "com.android.systemui.volume.VolumeDialogImpl\$CustomDialog",
            "com.android.systemui.globalactions.GlobalActionsDialogLite\$ActionsDialogLite",
            "com.android.systemui.biometrics.BiometricPromptDialog",
            "com.android.systemui.keyguard.KeyguardBouncer",
        )) {
            assertTrue("expected $cls excluded", SystemDialogPolicy.isExcludedSystemUiClass(cls))
            assertEquals(
                SystemDialogPolicy.Action.NONE,
                SystemDialogPolicy.decide(baseSnapshot(focusedWindowClass = cls, safeDismissButtonPresent = true)),
            )
        }
    }

    @Test
    fun accessibilityServiceWiresSystemDialogPolicyAndResetsBudget() {
        val dir = generateSequence(File(System.getProperty("user.dir") ?: ".")) { it.parentFile }
            .first { File(it, "apps/child-android/app/src/main").exists() }
        val src = File(
            dir,
            "apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt",
        ).readText()
        assertTrue(src.contains("SystemDialogPolicy.decide("))
        assertTrue(src.contains("SystemDialogPolicy.PanelScanState.UNKNOWN"))
        assertTrue(src.contains("scanTruncatedOrUnreadable"))
        assertTrue(src.contains("isBatteryLowOrPowerSave()"))
        assertTrue(src.contains("SystemDialogPolicy.Action.CLICK_SAFE_DISMISS"))
        assertTrue(src.contains("SystemDialogPolicy.Action.CLOSE_VIA_HOME"))
        assertTrue(src.contains("SystemDialogPolicy.Action.WAIT_BATTERY_DIALOG"))
        assertTrue(src.contains("shadeDialogHomeCloses = 0"))
    }
}
