package com.familyshield.agent.receivers

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1066 part A: the catch-up feed must alert for installs the broadcast missed, and must stay quiet
 * for everything else. Each row is a mutant of [InstallCatchUpPolicy].
 */
class InstallCatchUpPolicyTest {

    private val self = "com.familyshield.agent"
    private val now = 1_000_000_000_000L
    private val lastScan = now - 60_000L

    @Test
    fun `first run after pairing seeds and alerts for nothing`() {
        // Mutant: drop the null check and every app already on the phone pages the parent once.
        assertFalse(
            InstallCatchUpPolicy.shouldAlert(
                packageId = "com.example.chat",
                firstInstallMs = now - 86_400_000L,
                lastScanAtMs = null,
                selfPackage = self,
                lastAlertAtMs = null,
                nowMs = now,
            ),
        )
    }

    @Test
    fun `an app installed after the last scan alerts`() {
        assertTrue(
            InstallCatchUpPolicy.shouldAlert(
                packageId = "com.example.chat",
                firstInstallMs = now - 1_000L,
                lastScanAtMs = lastScan,
                selfPackage = self,
                lastAlertAtMs = null,
                nowMs = now,
            ),
        )
    }

    @Test
    fun `an update of an app installed before the scan does not alert`() {
        // The change feed reports updates as well as installs; firstInstallTime is what separates them.
        assertFalse(
            InstallCatchUpPolicy.shouldAlert(
                packageId = "com.example.chat",
                firstInstallMs = lastScan - 1L,
                lastScanAtMs = lastScan,
                selfPackage = self,
                lastAlertAtMs = null,
                nowMs = now,
            ),
        )
    }

    @Test
    fun `our own package never alerts`() {
        assertFalse(
            InstallCatchUpPolicy.shouldAlert(
                packageId = self,
                firstInstallMs = now - 1_000L,
                lastScanAtMs = lastScan,
                selfPackage = self,
                lastAlertAtMs = null,
                nowMs = now,
            ),
        )
    }

    @Test
    fun `the 24 hour throttle still applies to the catch-up path`() {
        assertFalse(
            InstallCatchUpPolicy.shouldAlert(
                packageId = "com.example.chat",
                firstInstallMs = now - 1_000L,
                lastScanAtMs = lastScan,
                selfPackage = self,
                lastAlertAtMs = now - 60_000L,
                nowMs = now,
            ),
        )
        assertTrue(
            InstallCatchUpPolicy.shouldAlert(
                packageId = "com.example.chat",
                firstInstallMs = now - 1_000L,
                lastScanAtMs = lastScan,
                selfPackage = self,
                lastAlertAtMs = now - InstallAlertPolicy.THROTTLE_WINDOW_MS,
                nowMs = now,
            ),
        )
    }

    @Test
    fun `a blank package id is ignored`() {
        assertFalse(
            InstallCatchUpPolicy.shouldAlert(
                packageId = "  ",
                firstInstallMs = now - 1_000L,
                lastScanAtMs = lastScan,
                selfPackage = self,
                lastAlertAtMs = null,
                nowMs = now,
            ),
        )
    }

    @Test
    fun `the cursor follows the reported sequence and holds on a quiet tick`() {
        assertEquals(7L, InstallCatchUpPolicy.nextSequence(null, 7L))
        assertEquals(9L, InstallCatchUpPolicy.nextSequence(7L, 9L))
        // A quiet tick keeps the cursor: rewinding would re-scan events already consumed.
        assertEquals(7L, InstallCatchUpPolicy.nextSequence(7L, null))
        assertNull(InstallCatchUpPolicy.nextSequence(null, null))
    }

    @Test
    fun `a lower sequence after a reboot is adopted, not ignored`() {
        // The platform counter is not documented as boot-stable. Keeping the stored high cursor would
        // suppress every install until the counter caught up; the seed rule still protects the parent.
        assertEquals(4L, InstallCatchUpPolicy.nextSequence(7L, 4L))
    }

    @Test
    fun `the cursor advances only when every needed alert was delivered`() {
        assertTrue(InstallCatchUpPolicy.cursorMayAdvance(emptyList()))
        assertTrue(InstallCatchUpPolicy.cursorMayAdvance(listOf(true, true)))
        // One failed POST holds the cursor so the feed reports the package again next tick.
        assertFalse(InstallCatchUpPolicy.cursorMayAdvance(listOf(true, false)))
    }
}
