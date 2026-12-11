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
 * #1706: brief accessibility unbind grace period (10 s when Settings still lists OSRA as enabled),
 * never dropping a real off past 10 s (offline retry or Doze-delayed worker), quick child off-and-on
 * alerting immediately, and at-most-once calm "back on" update per off/on pair.
 *
 * Mutants:
 * - Return `0L` for `ENABLED_BUT_NOT_BOUND` in `unbindAlertDelaySeconds`: `briefUnbindWithSettingStillOnWaitsGraceWindowAndRealSwitchOffAlertsImmediately` fails.
 * - Drop `reboundWithinGrace` from `shouldSuppressUnbindAlert` or `shouldCancelPendingOnRebind`:
 *   `offlinePastGraceAndDozeDelayedRealOffAreNeverDropped` fails.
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
    fun briefUnbind2sIsCancelledAndSuppressedWhilePersistentUnbindStillAlerts() {
        val t0 = 1_765_500_000_000L

        // Unbound 2 s with setting still enabled: rebind inside 10 s grace -> cancelled and suppressed.
        assertTrue(AccessibilityRecoveryPolicy.shouldCancelPendingOnRebind(disabledAtMs = t0, reboundAtMs = t0 + 2_000L))
        assertTrue(
            AccessibilityRecoveryPolicy.shouldSuppressUnbindAlert(
                recheckBeforeSend = true,
                runAttemptCount = 0,
                eventAtMs = t0,
                reboundAtMs = t0 + 2_000L,
                isServiceRunning = true,
                bindingState = AccessibilityBindingState.ENABLED_AND_BOUND,
            ),
        )
        // Still unbound after 10 s grace (MIUI Reject RestartService, reboundAtMs = 0) -> must NOT suppress.
        assertFalse(
            AccessibilityRecoveryPolicy.shouldSuppressUnbindAlert(
                recheckBeforeSend = true,
                runAttemptCount = 0,
                eventAtMs = t0,
                reboundAtMs = 0L,
                isServiceRunning = false,
                bindingState = AccessibilityBindingState.ENABLED_BUT_NOT_BOUND,
            ),
        )
        // Setting was turned OFF by the time grace expired -> must NOT suppress.
        assertFalse(
            AccessibilityRecoveryPolicy.shouldSuppressUnbindAlert(
                recheckBeforeSend = true,
                runAttemptCount = 0,
                eventAtMs = t0,
                reboundAtMs = 0L,
                isServiceRunning = false,
                bindingState = AccessibilityBindingState.DISABLED,
            ),
        )
    }

    @Test
    fun offlinePastGraceAndDozeDelayedRealOffAreNeverDropped() {
        val t0 = 1_765_500_000_000L

        // Fable/Claude row 1: unbound 15 s (offline, POST retrying) then rebound at +15 s ->
        // must NOT cancel pending retry on rebind, and retry (runAttemptCount > 0) must NOT suppress.
        assertFalse(AccessibilityRecoveryPolicy.shouldCancelPendingOnRebind(disabledAtMs = t0, reboundAtMs = t0 + 15_000L))
        assertFalse(
            AccessibilityRecoveryPolicy.shouldSuppressUnbindAlert(
                recheckBeforeSend = true,
                runAttemptCount = 1,
                eventAtMs = t0,
                reboundAtMs = t0 + 15_000L,
                isServiceRunning = true,
                bindingState = AccessibilityBindingState.ENABLED_AND_BOUND,
            ),
        )

        // Fable/Claude row 2: unbound 15 min, delayed worker held by Doze until min 15 after
        // service rebound at min 14 (first run, runAttemptCount == 0) -> rebind was past 10 s grace,
        // so neither onServiceConnected nor doWork may drop the real off alert.
        val reboundAt14Min = t0 + 14 * 60_000L
        assertFalse(AccessibilityRecoveryPolicy.shouldCancelPendingOnRebind(disabledAtMs = t0, reboundAtMs = reboundAt14Min))
        assertFalse(
            AccessibilityRecoveryPolicy.shouldSuppressUnbindAlert(
                recheckBeforeSend = true,
                runAttemptCount = 0,
                eventAtMs = t0,
                reboundAtMs = reboundAt14Min,
                isServiceRunning = true,
                bindingState = AccessibilityBindingState.ENABLED_AND_BOUND,
            ),
        )

        // Claude row 4: quick off-and-on by child (DISABLED in Settings, turned back on 1 s later) ->
        // immediate 0 s enqueue (`recheckBeforeSend = false`), NEVER suppressed even if rebound in 1 s.
        assertEquals(0L, AccessibilityRecoveryPolicy.unbindAlertDelaySeconds(AccessibilityBindingState.DISABLED))
        assertFalse(AccessibilityRecoveryPolicy.requiresRecheckBeforeSend(AccessibilityBindingState.DISABLED))
        assertFalse(
            AccessibilityRecoveryPolicy.shouldSuppressUnbindAlert(
                recheckBeforeSend = false,
                runAttemptCount = 0,
                eventAtMs = t0,
                reboundAtMs = t0 + 1_000L,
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
        assertTrue("worker clears pending work name once grace passes", workerSrc.contains("clearPendingAccessibilityOffWorkNameIfMatches"))
        assertTrue("worker guards expedited vs initialDelay", workerSrc.contains("shouldUseExpeditedWork(initialDelaySeconds)"))
        assertTrue("worker records reported off episode", workerSrc.contains("setAccessibilityOffReportedAt"))

        val serviceSrc = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        assertTrue("onServiceConnected cancels pending work only inside grace", serviceSrc.contains("shouldCancelPendingOnRebind"))
        assertTrue("onServiceConnected records rebind timestamp", serviceSrc.contains("setAccessibilityReboundAt"))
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
