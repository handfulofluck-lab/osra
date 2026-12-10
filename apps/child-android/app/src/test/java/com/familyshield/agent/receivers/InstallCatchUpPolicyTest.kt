package com.familyshield.agent.receivers

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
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
    fun `a lower sequence is adopted, not ignored`() {
        // A counter reset inside one boot is still a reset. Keeping the stored high cursor would
        // suppress every install until the counter caught up; the seed rule still protects the parent.
        assertEquals(4L, InstallCatchUpPolicy.nextSequence(7L, 4L))
    }

    @Test
    fun `a sequence from another boot is stale and is replaced, never carried`() {
        assertTrue(InstallCatchUpPolicy.sequenceIsStale(42L, 7, 8))
        // An unreadable boot identity cannot vouch for the stored sequence either.
        assertTrue(InstallCatchUpPolicy.sequenceIsStale(42L, null, 8))
        assertTrue(InstallCatchUpPolicy.sequenceIsStale(42L, 7, null))
        assertFalse(InstallCatchUpPolicy.sequenceIsStale(42L, 7, 7))
        // Nothing stored means nothing to discard: the first run is a seed, not a reset.
        assertFalse(InstallCatchUpPolicy.sequenceIsStale(null, null, 8))

        // Mutant: keep the stale cursor when the feed answers null after a reboot. Boot 8 would then
        // query 42 on every tick and receive null forever, so no install would ever alert again.
        assertEquals(0L, InstallCatchUpPolicy.nextSequence(42L, null, reset = true))
        assertEquals(3L, InstallCatchUpPolicy.nextSequence(42L, 3L, reset = true))
        // Without the reset flag a quiet tick still holds the cursor.
        assertEquals(42L, InstallCatchUpPolicy.nextSequence(42L, null))
    }

    @Test
    fun `a failed read holds the watermark even when it looks empty`() {
        // Mutant: treat a thrown read as an empty feed. The next tick then skips every install that
        // happened in the gap, because `lastScanAt` has already moved past them.
        assertEquals(
            InstallCatchUpPolicy.TickOutcome.HOLD,
            InstallCatchUpPolicy.tickOutcome(InstallCatchUpPolicy.FeedRead.Failed, emptyList()),
        )
        // A successful empty read is different: nothing changed, so the watermark may move.
        assertEquals(
            InstallCatchUpPolicy.TickOutcome.ADVANCE,
            InstallCatchUpPolicy.tickOutcome(InstallCatchUpPolicy.FeedRead.Empty(9L), emptyList()),
        )
    }

    @Test
    fun `one failed post holds the watermark for the whole tick`() {
        assertEquals(
            InstallCatchUpPolicy.TickOutcome.HOLD,
            InstallCatchUpPolicy.tickOutcome(InstallCatchUpPolicy.FeedRead.Changed(9L), listOf(true, false)),
        )
        assertEquals(
            InstallCatchUpPolicy.TickOutcome.ADVANCE,
            InstallCatchUpPolicy.tickOutcome(InstallCatchUpPolicy.FeedRead.Changed(9L), listOf(true, true)),
        )
    }

    @Test
    fun `a new boot queries from zero instead of the stored cursor`() {
        // Mutant: keep the stored high cursor across a reboot. The sequence resets per boot, so the
        // query returns null forever and every install after the reboot goes unalerted.
        assertEquals(0, InstallCatchUpPolicy.cursorForQuery(previousSequence = 42L, previousBoot = 7, currentBoot = 8))
        assertEquals(42, InstallCatchUpPolicy.cursorForQuery(previousSequence = 42L, previousBoot = 7, currentBoot = 7))
    }

    @Test
    fun `an unknown boot or no cursor queries from zero`() {
        assertEquals(0, InstallCatchUpPolicy.cursorForQuery(null, 7, 7))
        assertEquals(0, InstallCatchUpPolicy.cursorForQuery(42L, null, 7))
        assertEquals(0, InstallCatchUpPolicy.cursorForQuery(42L, 7, null))
    }

    @Test
    fun `a stored cursor outside the int range is clamped rather than crashing`() {
        assertEquals(Int.MAX_VALUE, InstallCatchUpPolicy.cursorForQuery(Long.MAX_VALUE, 7, 7))
        assertEquals(0, InstallCatchUpPolicy.cursorForQuery(-5L, 7, 7))
    }

    @Test
    fun `a package that is gone is finished, an unreadable one is retried`() {
        // osra-security#136: both used to be the same null, so a transient lookup advanced the cursor
        // past an app that may well be installed. Absence is done; a failed read is not.
        assertTrue(InstallCatchUpPolicy.countsAsDelivered(InstallCatchUpPolicy.FactsRead.ABSENT))
        assertTrue(InstallCatchUpPolicy.countsAsDelivered(InstallCatchUpPolicy.FactsRead.PRESENT))
        assertFalse(InstallCatchUpPolicy.countsAsDelivered(InstallCatchUpPolicy.FactsRead.RETRYABLE))
        // And a retryable read holds the whole tick, exactly like a failed POST.
        assertEquals(
            InstallCatchUpPolicy.TickOutcome.HOLD,
            InstallCatchUpPolicy.tickOutcome(InstallCatchUpPolicy.FeedRead.Changed(9L), listOf(false)),
        )
    }

    @Test
    fun `one install event has one dedupe key`() {
        // The receiver and the catch-up both call this, so the same install observed twice is one
        // server-side row. A reinstall is a new event and must not be swallowed by the old one.
        val first = InstallAlertPolicy.dedupeKey("com.example.chat", 1_700_000_000_000L)
        assertEquals(first, InstallAlertPolicy.dedupeKey("com.example.chat", 1_700_000_000_000L))
        assertNotEquals(first, InstallAlertPolicy.dedupeKey("com.example.chat", 1_700_000_600_000L))
        assertNotEquals(first, InstallAlertPolicy.dedupeKey("com.example.other", 1_700_000_000_000L))
    }
}
