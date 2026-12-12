package com.familyshield.agent.security

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1717 (Ahmed, Redmi / MIUI 14 Child 1788, 12 Dec): when the guard gate dismissed via `goHome()`,
 * the matched protected page (e.g. `ApplicationsDetailsActivity` in `com.miui.securitycenter` or
 * `InstalledAppDetails` in `com.android.settings`) stayed on top of the Settings task back stack.
 * Opening another Settings page later (Wi-Fi from Quick Settings) and pressing Back resurfaced the
 * stale protected page, re-triggering the guard and inflating the parent alert count from 1 to 3.
 *
 * Fail-first mutants (each fails on `main` before #1717 and breaks if removed):
 * - M1: Drop `requestSettingsTaskTeardownOnDismiss()` from `TamperGuardActivity.goHome()` ->
 *   `goHome requests Settings task teardown before falling back to Home` fails.
 * - M2: Drop `SettingsTaskTeardownPolicy.shouldSuppressGuard` from `guardProtectionScreens` ->
 *   `guardProtectionScreens suppresses re-triggers during teardown without delaying first guard` fails.
 * - M3: Drop `TYPE_ACCESSIBILITY_OVERLAY` or `GLOBAL_ACTION_BACK` or `onDestroy` cleanup from
 *   `AccessibilityMonitorService` -> `service tears down Settings task under opaque cover and cleans up onDestroy` fails.
 * - M4: Allow `LAUNCHER_UNINSTALL` or multi-window mode to start teardown ->
 *   `teardown only starts for full-screen system-task protection screens` fails.
 * - M5: Remove `MAX_BACK_STEPS` or `MAX_TEARDOWN_MS` bound ->
 *   `teardown bounds BACK count and wall-clock deadline and stops once protected screen clears` fails.
 */
class SettingsTaskTeardown1717Test {

    private val ownPkg = "com.familyshield.agent"

    @Test
    fun `teardown only starts for full-screen system-task protection screens`() {
        // MIUI Security Center and AOSP/One UI Settings App Info both qualify.
        assertTrue(
            SettingsTaskTeardownPolicy.shouldStartTeardown(
                guardedScreen = TamperScreen.APP_INFO,
                guardedPackage = "com.miui.securitycenter",
            ),
        )
        assertTrue(
            SettingsTaskTeardownPolicy.shouldStartTeardown(
                guardedScreen = TamperScreen.APP_INFO,
                guardedPackage = "com.android.settings",
            ),
        )
        assertTrue(
            SettingsTaskTeardownPolicy.shouldStartTeardown(
                guardedScreen = TamperScreen.DEACTIVATE_ADMIN,
                guardedPackage = "com.android.settings",
            ),
        )
        // Launcher uninstall dialogs and non-system packages must NOT run Settings BACK teardown.
        assertFalse(
            SettingsTaskTeardownPolicy.shouldStartTeardown(
                guardedScreen = TamperScreen.LAUNCHER_UNINSTALL,
                guardedPackage = "com.miui.home",
            ),
        )
        assertFalse(
            SettingsTaskTeardownPolicy.shouldStartTeardown(
                guardedScreen = TamperScreen.APP_INFO,
                guardedPackage = "com.miui.home",
            ),
        )
        // Multi-window and NONE must NOT start teardown.
        assertFalse(
            SettingsTaskTeardownPolicy.shouldStartTeardown(
                guardedScreen = TamperScreen.APP_INFO,
                guardedPackage = "com.android.settings",
                gateMultiWindow = true,
            ),
        )
        assertFalse(
            SettingsTaskTeardownPolicy.shouldStartTeardown(
                guardedScreen = TamperScreen.NONE,
                guardedPackage = "com.android.settings",
            ),
        )
        assertFalse(
            SettingsTaskTeardownPolicy.shouldStartTeardown(
                guardedScreen = TamperScreen.APP_INFO,
                guardedPackage = null,
            ),
        )
    }

    @Test
    fun `teardown pops protected Settings screen then finishes Home once safe screen or launcher appears`() {
        val start = 10_000L
        val state0 = SettingsTaskTeardownPolicy.State(
            targetPackage = "com.miui.securitycenter",
            startedAtMs = start,
        )

        // While TamperGuardTaskActivity is still finishing out of the foreground, wait.
        assertEquals(
            SettingsTaskTeardownPolicy.StepDecision.WAIT,
            SettingsTaskTeardownPolicy.nextStep(
                state = state0,
                activePackage = ownPkg,
                ownPackage = ownPkg,
                hasRootNode = true,
                classifiedScreen = TamperScreen.NONE,
                nowMs = start + 40L,
            ),
        )

        // When root node is transiently null mid-transition, wait rather than aborting step 0.
        assertEquals(
            SettingsTaskTeardownPolicy.StepDecision.WAIT,
            SettingsTaskTeardownPolicy.nextStep(
                state = state0,
                activePackage = "com.miui.securitycenter",
                ownPackage = ownPkg,
                hasRootNode = false,
                classifiedScreen = TamperScreen.NONE,
                nowMs = start + 80L,
            ),
        )

        // Stale ApplicationsDetailsActivity is in focus -> send GLOBAL_ACTION_BACK.
        assertEquals(
            SettingsTaskTeardownPolicy.StepDecision.SEND_BACK,
            SettingsTaskTeardownPolicy.nextStep(
                state = state0,
                activePackage = "com.miui.securitycenter",
                ownPackage = ownPkg,
                hasRootNode = true,
                classifiedScreen = TamperScreen.APP_INFO,
                nowMs = start + 110L,
            ),
        )

        val state1 = state0.copy(stepsSent = 1, lastBackSentAtMs = start + 110L)

        // Noisy event 40 ms after BACK while animation is in flight -> WAIT (do not double-press Back).
        assertEquals(
            SettingsTaskTeardownPolicy.StepDecision.WAIT,
            SettingsTaskTeardownPolicy.nextStep(
                state = state1,
                activePackage = "com.miui.securitycenter",
                ownPackage = ownPkg,
                hasRootNode = true,
                classifiedScreen = TamperScreen.APP_INFO,
                nowMs = start + 150L,
            ),
        )

        // Once BACK popped ApplicationsDetailsActivity to non-protected Settings App List -> FINISH_HOME.
        assertEquals(
            SettingsTaskTeardownPolicy.StepDecision.FINISH_HOME,
            SettingsTaskTeardownPolicy.nextStep(
                state = state1,
                activePackage = "com.miui.securitycenter",
                ownPackage = ownPkg,
                hasRootNode = true,
                classifiedScreen = TamperScreen.NONE,
                nowMs = start + 160L,
            ),
        )

        // Or if BACK popped the root activity straight to Launcher -> FINISH_HOME immediately.
        assertEquals(
            SettingsTaskTeardownPolicy.StepDecision.FINISH_HOME,
            SettingsTaskTeardownPolicy.nextStep(
                state = state1,
                activePackage = "com.miui.home",
                ownPackage = ownPkg,
                hasRootNode = true,
                classifiedScreen = TamperScreen.NONE,
                nowMs = start + 160L,
            ),
        )
    }

    @Test
    fun `teardown bounds BACK count and wall-clock deadline and stops once protected screen clears`() {
        val start = 20_000L
        val atCap = SettingsTaskTeardownPolicy.State(
            targetPackage = "com.android.settings",
            startedAtMs = start,
            stepsSent = SettingsTaskTeardownPolicy.MAX_BACK_STEPS,
            lastBackSentAtMs = start + 400L,
        )
        assertEquals(
            SettingsTaskTeardownPolicy.StepDecision.FINISH_HOME,
            SettingsTaskTeardownPolicy.nextStep(
                state = atCap,
                activePackage = "com.android.settings",
                ownPackage = ownPkg,
                hasRootNode = true,
                classifiedScreen = TamperScreen.APP_INFO,
                nowMs = start + 600L,
            ),
        )

        val underCap = SettingsTaskTeardownPolicy.State(
            targetPackage = "com.android.settings",
            startedAtMs = start,
            stepsSent = 1,
            lastBackSentAtMs = start + 100L,
        )
        // Past MAX_TEARDOWN_MS -> always FINISH_HOME.
        assertEquals(
            SettingsTaskTeardownPolicy.StepDecision.FINISH_HOME,
            SettingsTaskTeardownPolicy.nextStep(
                state = underCap,
                activePackage = "com.android.settings",
                ownPackage = ownPkg,
                hasRootNode = true,
                classifiedScreen = TamperScreen.APP_INFO,
                nowMs = start + SettingsTaskTeardownPolicy.MAX_TEARDOWN_MS,
            ),
        )
        // Backward clock jump -> fails closed to FINISH_HOME.
        assertEquals(
            SettingsTaskTeardownPolicy.StepDecision.FINISH_HOME,
            SettingsTaskTeardownPolicy.nextStep(
                state = underCap,
                activePackage = "com.android.settings",
                ownPackage = ownPkg,
                hasRootNode = true,
                classifiedScreen = TamperScreen.APP_INFO,
                nowMs = start - 1L,
            ),
        )
    }

    @Test
    fun `guard suppression during teardown is scoped to exact target package and expires cleanly for real second attempts`() {
        val start = 30_000L
        val state = SettingsTaskTeardownPolicy.State(
            targetPackage = "com.miui.securitycenter",
            startedAtMs = start,
        )

        // Same package inside window -> suppressed (no re-trigger, no count increment).
        assertTrue(SettingsTaskTeardownPolicy.shouldSuppressGuard(state, "com.miui.securitycenter", start + 200L))
        // Different package inside window -> NOT suppressed (real attempt elsewhere still guards).
        assertFalse(SettingsTaskTeardownPolicy.shouldSuppressGuard(state, "com.android.settings", start + 200L))
        // Expired window -> NOT suppressed (real second attempt counts as 2).
        assertFalse(
            SettingsTaskTeardownPolicy.shouldSuppressGuard(
                state,
                "com.miui.securitycenter",
                start + SettingsTaskTeardownPolicy.MAX_TEARDOWN_MS,
            ),
        )
        // Null state (after teardown finishes Home) -> NOT suppressed (real second attempt counts as 2).
        assertFalse(SettingsTaskTeardownPolicy.shouldSuppressGuard(null, "com.miui.securitycenter", start + 50L))
        // Backward clock jump -> fails closed (not suppressed).
        assertFalse(SettingsTaskTeardownPolicy.shouldSuppressGuard(state, "com.miui.securitycenter", start - 1L))
    }

    @Test
    fun `goHome requests Settings task teardown before falling back to Home`() {
        val gate = sourceFile("app/src/main/java/com/familyshield/agent/security/TamperGuardActivity.kt")
        val goHome = gate.substringAfter("private fun goHome()", missingDelimiterValue = "")
            .substringBefore("\n    }", missingDelimiterValue = "")
        val teardownIdx = goHome.indexOf("requestSettingsTaskTeardownOnDismiss()")
        val homeIdx = goHome.indexOf("Intent.CATEGORY_HOME")
        assertTrue("goHome requests Settings task teardown for guardGate", teardownIdx in 0 until homeIdx)
        assertTrue("goHome removes its own task when teardown handles Home", goHome.contains("finishAndRemoveTask()"))
        // Verified-PIN path must remain untouched (never triggers teardown).
        val verified = gate.substringAfter("if (pinStore.verify(entered)) {").substringBefore("} else {")
        assertFalse("correct PIN path does not tear down Settings", verified.contains("requestSettingsTaskTeardownOnDismiss"))
    }

    @Test
    fun `guardProtectionScreens suppresses re-triggers during teardown without delaying first guard`() {
        val service = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val guard = service.substringAfter("private fun guardProtectionScreens(", missingDelimiterValue = "")
            .substringBefore("private fun coverSharedProtectionScreens(", missingDelimiterValue = "")
        assertTrue(
            "guardProtectionScreens checks SettingsTaskTeardownPolicy.shouldSuppressGuard",
            guard.contains("SettingsTaskTeardownPolicy.shouldSuppressGuard("),
        )
        assertFalse("first guard still never sends BACK before opening the gate", guard.contains("GLOBAL_ACTION_BACK"))
    }

    @Test
    fun `service tears down Settings task under opaque cover and cleans up onDestroy`() {
        val service = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val startFn = service.substringAfter("internal fun startSettingsTaskTeardownOnDismiss()", missingDelimiterValue = "")
            .substringBefore("private fun showSettingsTeardownCover()", missingDelimiterValue = "")
        val coverFn = service.substringAfter("private fun showSettingsTeardownCover()", missingDelimiterValue = "")
            .substringBefore("private fun removeSettingsTeardownCover()", missingDelimiterValue = "")
        val advanceFn = service.substringAfter("private fun advanceSettingsTaskTeardown(", missingDelimiterValue = "")
            .substringBefore("private fun finishSettingsTaskTeardown(", missingDelimiterValue = "")
        val destroyFn = service.substringAfter("override fun onDestroy()", missingDelimiterValue = "")
            .substringBefore("override fun onAccessibilityEvent(", missingDelimiterValue = "")

        assertTrue("start checks policy", startFn.contains("SettingsTaskTeardownPolicy.shouldStartTeardown("))
        assertTrue("start attaches cover before accepting teardown", startFn.contains("if (!showSettingsTeardownCover()) return false"))
        assertTrue("start enforces hard deadline", startFn.contains("SettingsTaskTeardownPolicy.MAX_TEARDOWN_MS"))
        assertTrue("cover uses TYPE_ACCESSIBILITY_OVERLAY", coverFn.contains("TYPE_ACCESSIBILITY_OVERLAY"))
        assertTrue("cover stays non-focusable so BACK reaches Settings", coverFn.contains("FLAG_NOT_FOCUSABLE"))
        assertFalse("cover absorbs touches (must NOT be FLAG_NOT_TOUCHABLE)", coverFn.contains("FLAG_NOT_TOUCHABLE"))
        assertTrue("advance dispatches GLOBAL_ACTION_BACK on SEND_BACK", advanceFn.contains("performGlobalAction(GLOBAL_ACTION_BACK)"))
        assertTrue("onDestroy cleans up teardown state and cover", destroyFn.contains("finishSettingsTaskTeardown(sendHome = false)") && destroyFn.contains("removeSettingsTeardownCover()"))
    }

    private fun sourceFile(relative: String): String {
        val candidates = listOf(
            relative,
            relative.removePrefix("app/"),
        )
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            for (rel in candidates) {
                val candidate = File(dir, rel)
                if (candidate.isFile) return candidate.readText()
            }
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
