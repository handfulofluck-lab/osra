package com.familyshield.agent.security

import com.familyshield.agent.setup.AccessibilityBindingState
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1706: brief accessibility unbind grace period (10 s when Settings still lists OSRA as enabled)
 * and at-most-once "back on" recovery update after a reported off episode.
 *
 * Mutants:
 * - Return `0L` for `ENABLED_BUT_NOT_BOUND` in `unbindAlertDelaySeconds`: `briefUnbindWithSettingStillOnWaitsGraceWindowAndRealSwitchOffAlertsImmediately` fails.
 * - Return `false` unconditionally in `shouldSuppressUnbindAlert`: `rebindWithinGraceWindowSuppressesAlertWhilePersistentUnbindStillAlerts` fails.
 * - Ignore `ENABLED_BUT_NOT_BOUND` grace in `shouldDeferPollUnbound`: `pollDefersTransientUnboundInsideGraceWindowAndAlertsAfterGraceOrRealSwitchOff` fails.
 * - Drop `TYPE_ACCESSIBILITY_RESTORED` dedupe key or retry policy: `restoredUpdateKeyedOncePerOffEpisodeAndRetriesOffline` fails.
 * - Combine `setExpedited` with `setInitialDelay` in `TamperAlertWorker.enqueue`: `delayedWorkNeverCombinesExpeditedFlagAndSourceWiringIsIntact` fails.
 */
class AccessibilityUnbindRecovery1706Test {

    @Test
    fun briefUnbindWithSettingStillOnWaitsGraceWindowAndRealSwitchOffAlertsImmediately() {
        // Real switch-off (setting removed in Android Settings): immediate (0 s), no delayed recheck.
        assertEquals(0L, AccessibilityRecoveryPolicy.unbindAlertDelaySeconds(AccessibilityBindingState.DISABLED))
        assertFalse(AccessibilityRecoveryPolicy.requiresRecheckBeforeSend(AccessibilityBindingState.DISABLED))

        // Transient unbind while setting stays enabled (e.g. UiAutomation 1.7 s suspend): 10 s grace + recheck.
        assertEquals(
            AccessibilityRecoveryPolicy.BRIEF_UNBIND_GRACE_SECONDS,
            AccessibilityRecoveryPolicy.unbindAlertDelaySeconds(AccessibilityBindingState.ENABLED_BUT_NOT_BOUND),
        )
        assertEquals(10L, AccessibilityRecoveryPolicy.BRIEF_UNBIND_GRACE_SECONDS)
        assertTrue(AccessibilityRecoveryPolicy.requiresRecheckBeforeSend(AccessibilityBindingState.ENABLED_BUT_NOT_BOUND))

        // Already bound: do not enqueue at all.
        assertNull(AccessibilityRecoveryPolicy.unbindAlertDelaySeconds(AccessibilityBindingState.ENABLED_AND_BOUND))
        assertFalse(AccessibilityRecoveryPolicy.requiresRecheckBeforeSend(AccessibilityBindingState.ENABLED_AND_BOUND))
    }

    @Test
    fun rebindWithinGraceWindowSuppressesAlertWhilePersistentUnbindStillAlerts() {
        // Service rebound (isRunning = true) before the 10 s grace worker fires -> suppress.
        assertTrue(
            AccessibilityRecoveryPolicy.shouldSuppressUnbindAlert(
                recheckBeforeSend = true,
                runAttemptCount = 0,
                isServiceRunning = true,
                bindingState = AccessibilityBindingState.ENABLED_AND_BOUND,
            ),
        )
        // Binding state already ENABLED_AND_BOUND -> suppress even if flag races.
        assertTrue(
            AccessibilityRecoveryPolicy.shouldSuppressUnbindAlert(
                recheckBeforeSend = true,
                runAttemptCount = 0,
                isServiceRunning = false,
                bindingState = AccessibilityBindingState.ENABLED_AND_BOUND,
            ),
        )
        // Still unbound after 10 s grace (MIUI Reject RestartService) -> must NOT suppress.
        assertFalse(
            AccessibilityRecoveryPolicy.shouldSuppressUnbindAlert(
                recheckBeforeSend = true,
                runAttemptCount = 0,
                isServiceRunning = false,
                bindingState = AccessibilityBindingState.ENABLED_BUT_NOT_BOUND,
            ),
        )
        // Setting was turned OFF by the time grace expired -> must NOT suppress.
        assertFalse(
            AccessibilityRecoveryPolicy.shouldSuppressUnbindAlert(
                recheckBeforeSend = true,
                runAttemptCount = 0,
                isServiceRunning = false,
                bindingState = AccessibilityBindingState.DISABLED,
            ),
        )
        // Real switch-off (recheckBeforeSend = false) -> never suppressed.
        assertFalse(
            AccessibilityRecoveryPolicy.shouldSuppressUnbindAlert(
                recheckBeforeSend = false,
                runAttemptCount = 0,
                isServiceRunning = true,
                bindingState = AccessibilityBindingState.ENABLED_AND_BOUND,
            ),
        )
        // Retry after an already-confirmed off episode (runAttemptCount > 0) -> do not drop offline retry.
        assertFalse(
            AccessibilityRecoveryPolicy.shouldSuppressUnbindAlert(
                recheckBeforeSend = true,
                runAttemptCount = 1,
                isServiceRunning = true,
                bindingState = AccessibilityBindingState.ENABLED_AND_BOUND,
            ),
        )
    }

    @Test
    fun pollDefersTransientUnboundInsideGraceWindowAndAlertsAfterGraceOrRealSwitchOff() {
        val t0 = 1_765_500_000_000L

        // Real switch-off (DISABLED) never defers on poll.
        assertFalse(AccessibilityRecoveryPolicy.shouldDeferPollUnbound(AccessibilityBindingState.DISABLED, 0L, t0))
        assertFalse(AccessibilityRecoveryPolicy.shouldDeferPollUnbound(AccessibilityBindingState.DISABLED, t0, t0 + 1_000L))

        // First unbound sighting with setting still on: defers and schedules full 10 s grace.
        assertTrue(AccessibilityRecoveryPolicy.shouldDeferPollUnbound(AccessibilityBindingState.ENABLED_BUT_NOT_BOUND, 0L, t0))
        assertEquals(10L, AccessibilityRecoveryPolicy.remainingGraceSeconds(0L, t0))

        // 1.7 s after unbind (Redmi UiAutomation window): still inside grace -> defer.
        assertTrue(AccessibilityRecoveryPolicy.shouldDeferPollUnbound(AccessibilityBindingState.ENABLED_BUT_NOT_BOUND, t0, t0 + 1_700L))
        assertEquals(9L, AccessibilityRecoveryPolicy.remainingGraceSeconds(t0, t0 + 1_700L))

        // 9.9 s after unbind: still inside grace.
        assertTrue(AccessibilityRecoveryPolicy.shouldDeferPollUnbound(AccessibilityBindingState.ENABLED_BUT_NOT_BOUND, t0, t0 + 9_900L))
        assertEquals(1L, AccessibilityRecoveryPolicy.remainingGraceSeconds(t0, t0 + 9_900L))

        // At 10.0 s and beyond: grace elapsed -> alert now.
        assertFalse(AccessibilityRecoveryPolicy.shouldDeferPollUnbound(AccessibilityBindingState.ENABLED_BUT_NOT_BOUND, t0, t0 + 10_000L))
        assertEquals(0L, AccessibilityRecoveryPolicy.remainingGraceSeconds(t0, t0 + 10_000L))
    }

    @Test
    fun restoredUpdateKeyedOncePerOffEpisodeAndRetriesOffline() {
        assertFalse(AccessibilityRecoveryPolicy.shouldSendRestoredUpdate(paired = false, reportedOffAtMs = 10_000L))
        assertFalse(AccessibilityRecoveryPolicy.shouldSendRestoredUpdate(paired = true, reportedOffAtMs = 0L))
        assertTrue(AccessibilityRecoveryPolicy.shouldSendRestoredUpdate(paired = true, reportedOffAtMs = 10_000L))

        val k1 = TamperAlertWorker.dedupeKeyFor(
            type = TamperAlertWorker.TYPE_ACCESSIBILITY_RESTORED,
            deviceId = "dev-1706",
            guardWindow = null,
            app = "",
            layout = "",
            eventAtMs = 1_765_500_000_000L,
            adminRemovedAtMs = 0L,
        )
        val k1Retry = TamperAlertWorker.dedupeKeyFor(
            type = TamperAlertWorker.TYPE_ACCESSIBILITY_RESTORED,
            deviceId = "dev-1706",
            guardWindow = null,
            app = "",
            layout = "",
            eventAtMs = 1_765_500_000_000L,
            adminRemovedAtMs = 0L,
        )
        val k2 = TamperAlertWorker.dedupeKeyFor(
            type = TamperAlertWorker.TYPE_ACCESSIBILITY_RESTORED,
            deviceId = "dev-1706",
            guardWindow = null,
            app = "",
            layout = "",
            eventAtMs = 1_765_500_060_000L,
            adminRemovedAtMs = 0L,
        )
        assertEquals("dev-1706|accessibility_restored|1765500000000", k1)
        assertEquals(k1, k1Retry)
        assertNotEquals(k1, k2)
        assertEquals("info", TamperAlertWorker.severityFor(TamperAlertWorker.TYPE_ACCESSIBILITY_RESTORED))
        assertTrue(TamperAlertWorker.shouldRetry(TamperAlertWorker.TYPE_ACCESSIBILITY_RESTORED, runAttemptCount = 15))
        assertEquals(
            "tamper_alert_accessibility_restored_1765500000000",
            TamperAlertWorker.uniqueWorkName(TamperAlertWorker.TYPE_ACCESSIBILITY_RESTORED, 1_765_500_000_000L),
        )
        assertEquals(
            1_765_500_000_000L,
            TamperAlertWorker.workNameInstant(TamperAlertWorker.TYPE_ACCESSIBILITY_RESTORED, 1_765_500_000_000L, 0L),
        )
    }

    @Test
    fun delayedWorkNeverCombinesExpeditedFlagAndSourceWiringIsIntact() {
        assertTrue(AccessibilityRecoveryPolicy.shouldUseExpeditedWork(0L))
        assertFalse(AccessibilityRecoveryPolicy.shouldUseExpeditedWork(10L))

        val workerSrc = sourceFile("app/src/main/java/com/familyshield/agent/security/TamperAlertWorker.kt")
        assertTrue("worker checks shouldSuppressUnbindAlert before posting", workerSrc.contains("shouldSuppressUnbindAlert"))
        assertTrue("worker guards expedited vs initialDelay", workerSrc.contains("shouldUseExpeditedWork(initialDelaySeconds)"))
        assertTrue("worker records reported off episode", workerSrc.contains("setAccessibilityOffReportedAt"))

        val serviceSrc = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        assertTrue("onServiceConnected cancels pending grace work", serviceSrc.contains("consumePendingAccessibilityOffWorkName"))
        assertTrue("onServiceConnected consumes reported off episode once", serviceSrc.contains("consumeAccessibilityOffReportedAt"))
        assertTrue("onServiceConnected enqueues TYPE_ACCESSIBILITY_RESTORED", serviceSrc.contains("TYPE_ACCESSIBILITY_RESTORED"))
        assertTrue("onUnbind uses unbindAlertDelaySeconds", serviceSrc.contains("unbindAlertDelaySeconds"))

        val receiverSrc = sourceFile("app/src/main/java/com/familyshield/agent/receivers/AccessibilityOffReceiver.kt")
        assertTrue("poll defers inside transient grace window", receiverSrc.contains("shouldDeferPollUnbound"))
        assertTrue("poll records reported off episode on success", receiverSrc.contains("setAccessibilityOffReportedAt"))
    }

    private fun sourceFile(relPath: String): String {
        val candidates = listOf(
            File(relPath.removePrefix("app/")),
            File(relPath),
            File("apps/child-android/$relPath"),
        )
        val file = candidates.firstOrNull { it.exists() }
            ?: error("Could not locate $relPath from ${File(".").absolutePath}")
        return file.readText()
    }
}
