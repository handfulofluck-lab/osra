package com.familyshield.agent.security

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Issue #1576 (Ahmed, Redmi Note 10S / MIUI 14, child 1601):
 * One home-screen Uninstall (`com.miui.home` → `launcher_uninstall`) followed by BACK on the PIN
 * gate (`TamperGuardActivity.goHome()`) was reported to the parent as "2 attempts", because ~300 ms
 * after HOME, MIUI's still-closing uninstall dialog (`Launcher EXITING`) emitted a trailing
 * window-state event for the same `(screen, package)`. Because `goHome()` had already paused the
 * gate (`showing = false`) after it had resumed once (`resumedSince = true`), [GuardDebouncePolicy]
 * did not suppress it.
 *
 * Mutants:
 * - Return `false` unconditionally from [GuardDismissSettlePolicy.shouldIgnoreTeardown] ->
 *   [detect then BACK-HOME then closing dialog teardown keeps attempt count at 1] goes red.
 * - Drop the `dismissedHomeMs >= lastGuardMs` check ->
 *   [leaving gate via Recents without goHome is never suppressed (#533)] goes red.
 * - Drop the `(screen, package)` equality check ->
 *   [a different screen or package inside the settle window is still guarded and counted] goes red.
 * - Drop `explicitUserTrigger` ->
 *   [a genuine fast Signal-2 tap inside the settle window still counts as attempt 2] goes red.
 * - Drop `gateMultiWindow` ->
 *   [multi-window never suppresses teardown (osra-security#7)] goes red.
 * - Drop `SETTLE_WINDOW_MS` upper bound ->
 *   [a genuine retry after the settle window counts as attempt 2] goes red.
 * - Remove `lastDismissedHomeMs` write from `TamperGuardActivity.goHome()` or remove `if (guardGate)` ->
 *   [wiring records dismissal timestamp on guard goHome and checks settle policy] goes red.
 */
class GuardDismissSettlePolicy1576Test {

    private val tGuard = 1_000_000L
    private val tGoHome = tGuard + 1_300L // matches 21:08:14.1 -> 21:08:15.4 in #1576 logcat

    @Test
    fun `detect then BACK-HOME then closing dialog teardown keeps attempt count at 1`() {
        // Attempt 1 at 21:08:14.1: MIUI launcher uninstall dialog detected.
        var window: GuardAttemptWindow.State? = null
        val first = GuardAttemptWindow.record(window, tGuard, TamperScreen.LAUNCHER_UNINSTALL.name.lowercase())
        window = first.state
        assertEquals(1, window.count)

        // 21:08:15.4: BACK on PIN gate -> TamperGuardTaskActivity.goHome() records dismissal.
        // 21:08:15.7 (+300 ms): MIUI's closing dialog emits trailing TYPE_WINDOW_STATE_CHANGED.
        val tTeardown = tGoHome + 300L
        val ignored = GuardDismissSettlePolicy.shouldIgnoreTeardown(
            nowMs = tTeardown,
            lastGuardMs = tGuard,
            dismissedHomeMs = tGoHome,
            guardedScreen = TamperScreen.LAUNCHER_UNINSTALL,
            guardedPackage = "com.miui.home",
            currentScreen = TamperScreen.LAUNCHER_UNINSTALL,
            currentPackage = "com.miui.home",
            gateMultiWindow = false,
            explicitUserTrigger = false,
        )
        assertTrue("trailing teardown of the same dialog 300 ms after goHome must be ignored", ignored)
        if (!ignored) {
            window = GuardAttemptWindow.record(window, tTeardown, TamperScreen.LAUNCHER_UNINSTALL.name.lowercase()).state
        }
        assertEquals("one user action must stay counted as 1", 1, window.count)

        // Still ignored right up to the boundary (SETTLE_WINDOW_MS - 1).
        assertTrue(
            GuardDismissSettlePolicy.shouldIgnoreTeardown(
                nowMs = tGoHome + GuardDismissSettlePolicy.SETTLE_WINDOW_MS - 1L,
                lastGuardMs = tGuard,
                dismissedHomeMs = tGoHome,
                guardedScreen = TamperScreen.LAUNCHER_UNINSTALL,
                guardedPackage = "com.miui.home",
                currentScreen = TamperScreen.LAUNCHER_UNINSTALL,
                currentPackage = "com.miui.home",
            ),
        )
    }

    @Test
    fun `a genuine retry after the settle window counts as attempt 2`() {
        val first = GuardAttemptWindow.record(null, tGuard, TamperScreen.LAUNCHER_UNINSTALL.name.lowercase())
        val tRetry = tGoHome + GuardDismissSettlePolicy.SETTLE_WINDOW_MS
        val ignored = GuardDismissSettlePolicy.shouldIgnoreTeardown(
            nowMs = tRetry,
            lastGuardMs = tGuard,
            dismissedHomeMs = tGoHome,
            guardedScreen = TamperScreen.LAUNCHER_UNINSTALL,
            guardedPackage = "com.miui.home",
            currentScreen = TamperScreen.LAUNCHER_UNINSTALL,
            currentPackage = "com.miui.home",
        )
        assertFalse("exact SETTLE_WINDOW_MS boundary must no longer suppress", ignored)
        val second = GuardAttemptWindow.record(first.state, tRetry, TamperScreen.LAUNCHER_UNINSTALL.name.lowercase())
        assertEquals(2, second.state.count)
    }

    @Test
    fun `a genuine fast Signal-2 tap inside the settle window still counts as attempt 2`() {
        assertFalse(
            "explicit fresh user Uninstall tap (Signal 2) must never be suppressed",
            GuardDismissSettlePolicy.shouldIgnoreTeardown(
                nowMs = tGoHome + 400L,
                lastGuardMs = tGuard,
                dismissedHomeMs = tGoHome,
                guardedScreen = TamperScreen.LAUNCHER_UNINSTALL,
                guardedPackage = "com.miui.home",
                currentScreen = TamperScreen.LAUNCHER_UNINSTALL,
                currentPackage = "com.miui.home",
                explicitUserTrigger = true,
            ),
        )
    }

    @Test
    fun `leaving gate via Recents without goHome is never suppressed (#533)`() {
        // Never dismissed via goHome (0L), or dismissed from an earlier guard before tGuard.
        assertFalse(
            GuardDismissSettlePolicy.shouldIgnoreTeardown(
                nowMs = tGuard + 900L,
                lastGuardMs = tGuard,
                dismissedHomeMs = 0L,
                guardedScreen = TamperScreen.APP_INFO,
                guardedPackage = "com.android.settings",
                currentScreen = TamperScreen.APP_INFO,
                currentPackage = "com.android.settings",
            ),
        )
        assertFalse(
            GuardDismissSettlePolicy.shouldIgnoreTeardown(
                nowMs = tGuard + 900L,
                lastGuardMs = tGuard,
                dismissedHomeMs = tGuard - 10L,
                guardedScreen = TamperScreen.APP_INFO,
                guardedPackage = "com.android.settings",
                currentScreen = TamperScreen.APP_INFO,
                currentPackage = "com.android.settings",
            ),
        )
    }

    @Test
    fun `a different screen or package inside the settle window is still guarded and counted`() {
        // Different screen in the same package
        assertFalse(
            GuardDismissSettlePolicy.shouldIgnoreTeardown(
                nowMs = tGoHome + 300L,
                lastGuardMs = tGuard,
                dismissedHomeMs = tGoHome,
                guardedScreen = TamperScreen.APP_INFO,
                guardedPackage = "com.android.settings",
                currentScreen = TamperScreen.DEACTIVATE_ADMIN,
                currentPackage = "com.android.settings",
            ),
        )
        // Different package
        assertFalse(
            GuardDismissSettlePolicy.shouldIgnoreTeardown(
                nowMs = tGoHome + 300L,
                lastGuardMs = tGuard,
                dismissedHomeMs = tGoHome,
                guardedScreen = TamperScreen.LAUNCHER_UNINSTALL,
                guardedPackage = "com.miui.home",
                currentScreen = TamperScreen.UNINSTALL,
                currentPackage = "com.google.android.packageinstaller",
            ),
        )
    }

    @Test
    fun `multi-window and backwards clock fail closed`() {
        assertFalse(
            "osra-security#7: multi-window must never suppress",
            GuardDismissSettlePolicy.shouldIgnoreTeardown(
                nowMs = tGoHome + 300L,
                lastGuardMs = tGuard,
                dismissedHomeMs = tGoHome,
                guardedScreen = TamperScreen.LAUNCHER_UNINSTALL,
                guardedPackage = "com.miui.home",
                currentScreen = TamperScreen.LAUNCHER_UNINSTALL,
                currentPackage = "com.miui.home",
                gateMultiWindow = true,
            ),
        )
        assertFalse(
            "clock moving backwards must fail closed",
            GuardDismissSettlePolicy.shouldIgnoreTeardown(
                nowMs = tGoHome - 1L,
                lastGuardMs = tGuard,
                dismissedHomeMs = tGoHome,
                guardedScreen = TamperScreen.LAUNCHER_UNINSTALL,
                guardedPackage = "com.miui.home",
                currentScreen = TamperScreen.LAUNCHER_UNINSTALL,
                currentPackage = "com.miui.home",
            ),
        )
    }

    @Test
    fun `shouldClearOnWindowChange clears when another non-OSRA package takes foreground`() {
        val own = "com.osratech.child.full"
        // Leaving Settings onto Home clears the pending Settings settle window immediately.
        assertTrue(GuardDismissSettlePolicy.shouldClearOnWindowChange("com.miui.home", "com.android.settings", own))
        // Staying on the same guarded package (e.g. MIUI launcher during dialog teardown) does not clear early.
        assertFalse(GuardDismissSettlePolicy.shouldClearOnWindowChange("com.miui.home", "com.miui.home", own))
        // OSRA's own PIN gate finishing does not clear the settle window.
        assertFalse(GuardDismissSettlePolicy.shouldClearOnWindowChange(own, "com.miui.home", own))
        // Null/blank packages do not clear.
        assertFalse(GuardDismissSettlePolicy.shouldClearOnWindowChange(null, "com.miui.home", own))
        assertFalse(GuardDismissSettlePolicy.shouldClearOnWindowChange("com.miui.home", null, own))
    }

    @Test
    fun `wiring records dismissal timestamp on guard goHome and checks settle policy`() {
        val gate = sourceFile("app/src/main/java/com/familyshield/agent/security/TamperGuardActivity.kt")
        val service = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")

        val goHome = gate.substringAfter("private fun goHome()", missingDelimiterValue = "")
            .substringBefore("\n    }", missingDelimiterValue = "")
        assertTrue(
            "goHome must record dismissal time only for the guard gate",
            goHome.contains("if (guardGate) GuardGateState.lastDismissedHomeMs = System.currentTimeMillis()"),
        )

        val guardLauncher = service.substringAfter("private fun guardLauncherUninstall(", missingDelimiterValue = "")
            .substringBefore("private fun stepIn(", missingDelimiterValue = "")
        assertTrue(
            "guardLauncherUninstall must check GuardDismissSettlePolicy.shouldIgnoreTeardown",
            guardLauncher.contains("GuardDismissSettlePolicy.shouldIgnoreTeardown("),
        )
        assertTrue(
            "guardLauncherUninstall must record guardedScreen and guardedPackage",
            guardLauncher.contains("guardedScreen = screen") && guardLauncher.contains("guardedPackage = pkg"),
        )

        val guardProtection = service.substringAfter("private fun guardProtectionScreens(", missingDelimiterValue = "")
            .substringBefore("private fun agentLabels(", missingDelimiterValue = "")
        assertTrue(
            "guardProtectionScreens must clear settle window on foreground package change",
            guardProtection.contains("GuardDismissSettlePolicy.shouldClearOnWindowChange("),
        )
        assertTrue(
            "guardProtectionScreens must check GuardDismissSettlePolicy.shouldIgnoreTeardown",
            guardProtection.contains("GuardDismissSettlePolicy.shouldIgnoreTeardown("),
        )
        assertTrue(
            "guardProtectionScreens must record guardedScreen and guardedPackage",
            guardProtection.contains("guardedScreen = screen") && guardProtection.contains("guardedPackage = pkg"),
        )

        val launcherView = service.substringAfter("private fun onLauncherViewEvent(", missingDelimiterValue = "")
            .substringBefore("private fun guardLauncherUninstall(", missingDelimiterValue = "")
        assertTrue(
            "Signal 2 fresh tap must pass explicitUserTrigger = true",
            launcherView.contains("explicitUserTrigger = true"),
        )
    }

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
