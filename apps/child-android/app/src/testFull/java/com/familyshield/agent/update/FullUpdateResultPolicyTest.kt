package com.familyshield.agent.update

import android.content.pm.PackageInstaller
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1646: unit tests for every [PackageInstaller] session result status, the one-alert-per-version
 * rule, dedupe key stability, and no-raw-code alert copy.
 *
 * Mutants caught:
 * - M1: Stop classifying `STATUS_FAILURE_ABORTED` or `STATUS_FAILURE_BLOCKED` (with
 *   `confirmationShown = true`) as `DECLINED` -> post-prompt per-status tests fail.
 * - M2: Ignore `confirmationShown = false` on `STATUS_FAILURE_ABORTED` / `STATUS_FAILURE_BLOCKED`
 *   -> pre-prompt OEM refusal test (MIUI `PKMSImpl: Permission denied`) fails.
 * - M3: Classify bare `STATUS_FAILURE` or `STORAGE`/`CONFLICT`/`INCOMPATIBLE`/`INVALID` as
 *   `DECLINED` -> non-user system-failure tests fail.
 * - M4: Drop `targetVersion != lastAlertedVersion` in `shouldAlertDeclined` -> one-alert-per-version
 *   test fails.
 * - M5: Include raw `STATUS_FAILURE_*` text in `buildDeclinedAlert` title/body -> no-raw-code test fails.
 */
class FullUpdateResultPolicyTest {

    @Test
    fun `STATUS_PENDING_USER_ACTION routes to confirmation guide`() {
        val result = FullUpdateResultPolicy.classify(PackageInstaller.STATUS_PENDING_USER_ACTION)
        assertEquals(FullUpdateResultPolicy.Outcome.NEEDS_CONFIRMATION, result.outcome)
        assertNull(result.reason)
    }

    @Test
    fun `STATUS_SUCCESS classifies as installed with no decline alert`() {
        val result = FullUpdateResultPolicy.classify(PackageInstaller.STATUS_SUCCESS)
        assertEquals(FullUpdateResultPolicy.Outcome.INSTALLED, result.outcome)
        assertNull(result.reason)
    }

    @Test
    fun `STATUS_FAILURE_ABORTED alerts immediately only when confirmation was shown`() {
        val shown = FullUpdateResultPolicy.classify(
            PackageInstaller.STATUS_FAILURE_ABORTED,
            confirmationShown = true,
        )
        assertEquals(FullUpdateResultPolicy.Outcome.DECLINED, shown.outcome)
        assertEquals(FullUpdateResultPolicy.REASON_ABORTED, shown.reason)

        // Pre-prompt OEM refusal (e.g. MIUI PKMSImpl assertCallerAndPackage: Permission denied)
        // must NOT accuse the child; leaves the device to the 24 h backstop.
        val prePrompt = FullUpdateResultPolicy.classify(
            PackageInstaller.STATUS_FAILURE_ABORTED,
            confirmationShown = false,
        )
        assertEquals(FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE, prePrompt.outcome)
        assertNull(prePrompt.reason)
    }

    @Test
    fun `STATUS_FAILURE_BLOCKED alerts immediately only when confirmation was shown`() {
        val shown = FullUpdateResultPolicy.classify(
            PackageInstaller.STATUS_FAILURE_BLOCKED,
            confirmationShown = true,
        )
        assertEquals(FullUpdateResultPolicy.Outcome.DECLINED, shown.outcome)
        assertEquals(FullUpdateResultPolicy.REASON_BLOCKED, shown.reason)

        val prePrompt = FullUpdateResultPolicy.classify(
            PackageInstaller.STATUS_FAILURE_BLOCKED,
            confirmationShown = false,
        )
        assertEquals(FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE, prePrompt.outcome)
        assertNull(prePrompt.reason)
    }

    @Test
    fun `generic STATUS_FAILURE is treated as system failure regardless of confirmationShown`() {
        for (shown in listOf(false, true)) {
            val result = FullUpdateResultPolicy.classify(
                PackageInstaller.STATUS_FAILURE,
                confirmationShown = shown,
            )
            assertEquals(FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE, result.outcome)
            assertNull(result.reason)
        }
    }

    @Test
    fun `non-user system failures do not raise update_declined`() {
        val nonUserStatuses = listOf(
            PackageInstaller.STATUS_FAILURE_CONFLICT,
            PackageInstaller.STATUS_FAILURE_INCOMPATIBLE,
            PackageInstaller.STATUS_FAILURE_INVALID,
            PackageInstaller.STATUS_FAILURE_STORAGE,
        )
        for (status in nonUserStatuses) {
            for (shown in listOf(false, true)) {
                val result = FullUpdateResultPolicy.classify(status, confirmationShown = shown)
                assertEquals("status=$status must not blame child", FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE, result.outcome)
                assertNull(result.reason)
            }
        }
    }

    @Test
    fun `matchesPromptedSession binds confirmationShown to the exact session and target build`() {
        assertTrue(FullUpdateResultPolicy.matchesPromptedSession(42, 1719L, 42, 1719L))
        assertFalse(FullUpdateResultPolicy.matchesPromptedSession(41, 1719L, 42, 1719L))
        assertFalse(FullUpdateResultPolicy.matchesPromptedSession(42, 1718L, 42, 1719L))
        assertFalse(FullUpdateResultPolicy.matchesPromptedSession(-1, 0L, 42, 1719L))
        assertTrue(FullUpdateResultPolicy.matchesPromptedSession(42, 1719L, -1, 1719L))
    }

    @Test
    fun `one-alert-per-version suppresses repeats for same build and arms for newer build`() {
        assertTrue(FullUpdateResultPolicy.shouldAlertDeclined(targetVersion = 1719L, lastAlertedVersion = 0L))
        assertFalse(FullUpdateResultPolicy.shouldAlertDeclined(targetVersion = 1719L, lastAlertedVersion = 1719L))
        assertTrue(FullUpdateResultPolicy.shouldAlertDeclined(targetVersion = 1720L, lastAlertedVersion = 1719L))
        assertFalse(FullUpdateResultPolicy.shouldAlertDeclined(targetVersion = 0L, lastAlertedVersion = 0L))
        assertFalse(FullUpdateResultPolicy.shouldAlertDeclined(targetVersion = -1L, lastAlertedVersion = 0L))
    }

    @Test
    fun `declined alert carries category update_declined, version dedupeKey, and zero raw status codes`() {
        val alert = FullUpdateResultPolicy.buildDeclinedAlert(
            childId = "child-1",
            deviceId = "dev-1",
            targetVersion = 1719L,
            reason = FullUpdateResultPolicy.REASON_BLOCKED,
        )
        assertEquals("update_declined", alert.category)
        assertEquals("warning", alert.severity)
        assertEquals("dev-1|update_declined|1719", alert.dedupeKey)
        assertEquals("1719", alert.metadata["targetBuild"])
        assertEquals("blocked", alert.metadata["reason"])
        assertFalse(alert.title.contains("STATUS_FAILURE"))
        assertFalse(alert.body.contains("STATUS_FAILURE"))
        assertFalse(alert.body.contains("ABORTED"))
        assertFalse(alert.body.contains("BLOCKED"))
        assertNull(FullUpdateResultPolicy.dedupeKey(null, 1719L))
        assertNull(FullUpdateResultPolicy.dedupeKey("dev-1", 0L))
    }
}
