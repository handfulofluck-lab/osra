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
 * - Removing `hasPanelMarker != false` allows dialog policy to fire on the notification panel or on
 *   unreadable (`null`) scans, breaking `panelOpenOrUnreadableFailsClosed`.
 * - Allowing a battery title to override `CONNECTIVITY_DIALOG_IDS` breaks
 *   `connectivityDialogCannotMasqueradeAsBatteryDialog`.
 * - Sending Home on a recognized battery dialog breaks `batteryDialogWaitsWithoutHome`.
 * - Removing `SAFE_DISMISS_BUTTON_IDS` breaks `internetDialogUsesSafeNonHomeDismissEvenWhenHomeDisabled`.
 * - Removing the `MAX_DIALOG_HOME_CLOSES` cap breaks `unrecognizedSystemDialogClosesOnceViaHomeWhenEnabled`.
 */
class SystemDialogPolicyTest {

    private fun baseSnapshot(
        focusedPackage: String? = ShadePolicy.SHADE_PACKAGE,
        focusedIsSystemType: Boolean? = true,
        focusedWindowClass: String? = "com.android.systemui.statusbar.phone.SystemUIDialog",
        focusedWindowTitle: String? = null,
        hasPanelMarker: Boolean? = false,
        safeDismissButtonPresent: Boolean = false,
        viewIds: Set<String> = emptySet(),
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
        focusedWindowTitle = focusedWindowTitle,
        hasPanelMarker = hasPanelMarker,
        safeDismissButtonPresent = safeDismissButtonPresent,
        viewIds = viewIds,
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
    fun batteryDialogWaitsWithoutHome() {
        val action = SystemDialogPolicy.decide(
            baseSnapshot(
                focusedWindowTitle = "Switch to Extreme Battery Saver?",
                viewIds = setOf("android:id/alertTitle", "android:id/button1", "android:id/button2"),
            ),
        )
        assertEquals(SystemDialogPolicy.Action.WAIT_BATTERY_DIALOG, action)
    }

    @Test
    fun internetDialogUsesSafeNonHomeDismissEvenWhenHomeDisabled() {
        val action = SystemDialogPolicy.decide(
            baseSnapshot(
                focusedWindowTitle = "Internet",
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
    fun connectivityDialogCannotMasqueradeAsBatteryDialog() {
        assertFalse(
            SystemDialogPolicy.isBatteryDialog(
                windowTitle = "Battery & Wi-Fi",
                viewIds = setOf("com.android.systemui:id/wifi_toggle"),
            ),
        )
        val action = SystemDialogPolicy.decide(
            baseSnapshot(
                focusedWindowTitle = "Battery & Wi-Fi",
                safeDismissButtonPresent = true,
                viewIds = setOf("com.android.systemui:id/wifi_toggle", "com.android.systemui:id/done_button"),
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
                    focusedWindowTitle = "Quick tile dialog",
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
                    focusedWindowTitle = "Quick tile dialog",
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
                    focusedWindowTitle = "Quick tile dialog",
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
    fun panelOpenOrUnreadableFailsClosed() {
        assertEquals(
            SystemDialogPolicy.Action.NONE,
            SystemDialogPolicy.decide(baseSnapshot(hasPanelMarker = true, safeDismissButtonPresent = true)),
        )
        assertEquals(
            SystemDialogPolicy.Action.NONE,
            SystemDialogPolicy.decide(baseSnapshot(hasPanelMarker = null, safeDismissButtonPresent = true)),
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
        val dir = generateSequence(File(System.getProperty("user.dir"))) { it.parentFile }
            .first { File(it, "apps/child-android/app/src/main").exists() }
        val src = File(
            dir,
            "apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt",
        ).readText()
        assertTrue(src.contains("SystemDialogPolicy.decide("))
        assertTrue(src.contains("SystemDialogPolicy.Action.CLICK_SAFE_DISMISS"))
        assertTrue(src.contains("SystemDialogPolicy.Action.CLOSE_VIA_HOME"))
        assertTrue(src.contains("SystemDialogPolicy.Action.WAIT_BATTERY_DIALOG"))
        assertTrue(src.contains("shadeDialogHomeCloses = 0"))
    }
}
