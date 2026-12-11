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
 * - M1: Stop classifying `STATUS_FAILURE_ABORTED` or `STATUS_FAILURE_BLOCKED` as `DECLINED` ->
 *   the per-status tests fail.
 * - M2: Classify `STATUS_FAILURE_STORAGE` / `STATUS_FAILURE_CONFLICT` / `STATUS_FAILURE_INCOMPATIBLE`
 *   / `STATUS_FAILURE_INVALID` as `DECLINED` -> non-user system-failure tests fail.
 * - M3: Drop `targetVersion != lastAlertedVersion` in `shouldAlertDeclined` -> one-alert-per-version
 *   test fails.
 * - M4: Include raw `STATUS_FAILURE_*` text in `buildDeclinedAlert` title/body -> no-raw-code test fails.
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
    fun `STATUS_FAILURE_ABORTED alerts immediately as declined`() {
        val result = FullUpdateResultPolicy.classify(PackageInstaller.STATUS_FAILURE_ABORTED)
        assertEquals(FullUpdateResultPolicy.Outcome.DECLINED, result.outcome)
        assertEquals(FullUpdateResultPolicy.REASON_ABORTED, result.reason)
    }

    @Test
    fun `STATUS_FAILURE_BLOCKED alerts immediately as declined`() {
        val result = FullUpdateResultPolicy.classify(PackageInstaller.STATUS_FAILURE_BLOCKED)
        assertEquals(FullUpdateResultPolicy.Outcome.DECLINED, result.outcome)
        assertEquals(FullUpdateResultPolicy.REASON_BLOCKED, result.reason)
    }

    @Test
    fun `generic STATUS_FAILURE alerts immediately as declined`() {
        val result = FullUpdateResultPolicy.classify(PackageInstaller.STATUS_FAILURE)
        assertEquals(FullUpdateResultPolicy.Outcome.DECLINED, result.outcome)
        assertEquals(FullUpdateResultPolicy.REASON_FAILURE, result.reason)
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
            val result = FullUpdateResultPolicy.classify(status)
            assertEquals("status=$status must not blame child", FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE, result.outcome)
            assertNull(result.reason)
        }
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
