package com.familyshield.agent.sos

import com.familyshield.agent.network.dto.AlertDto
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * #2027: how long an SOS waited on the phone. The time of day never comes in, so a wrong clock, or one that is
 * corrected while the SOS waits, cannot make a fresh SOS look old.
 *
 * Mutants: leave the start count out of the comparison; keep the value of the first attempt for the next one.
 */
class SosTapTest {

    private val tap = SosTap(elapsedMs = 5_000_000L, bootCount = 7)
    private val alert = AlertDto(
        childId = "child-1",
        deviceId = "dev-1",
        severity = "critical",
        category = "sos",
        title = "SOS from Pixel",
        body = "Your child pressed the SOS button",
        metadata = mapOf("deviceId" to "dev-1", "tappedAt" to "2026-12-23T10:00:00Z"),
        dedupeKey = "sos:dev-1:1",
    )

    @Test
    fun `eight hours of sleep count in full`() {
        val waited = 8 * 3_600_000L
        assertEquals(waited, tap.waitedMs(tap.elapsedMs + waited, 7))
    }

    @Test
    fun `after a restart, or when that cannot be told, nothing is sent`() {
        assertNull(tap.waitedMs(tap.elapsedMs + 60_000L, 8))
        assertNull(tap.waitedMs(tap.elapsedMs + 60_000L, null))
        assertNull(tap.waitedMs(tap.elapsedMs - 1L, 7))
        assertEquals(alert, alert.waitedSince(tap, tap.elapsedMs + 60_000L, 8))
        assertEquals(alert, alert.waitedSince(null, 60_000L, 7))
    }

    @Test
    fun `every attempt carries its own wait and nothing else changes`() {
        for (waited in listOf(0L, 60_000L, 600_000L)) {
            val sent = alert.waitedSince(tap, tap.elapsedMs + waited, 7)
            assertEquals(alert.metadata + ("waitedMs" to "$waited"), sent.metadata)
            assertEquals(alert, sent.copy(metadata = alert.metadata))
        }
    }

    @Test
    fun `the queue and the copy on disk keep the tap`() {
        val queued = SosAlertCodec.Queued(alert, tappedAtMs = 1L, retryIndex = 3, tap = tap)
        assertEquals(queued, SosAlertCodec.decode(SosAlertCodec.encode(queued)))
        val stored = SosPendingRecord.encode(SosAlertCodec.encode(queued))
        assertEquals(queued, SosAlertCodec.decode(SosPendingRecord.decode(stored)))
    }

    @Test
    fun `an SOS queued by an older version has no tap and is still sent`() {
        val old = SosAlertCodec.encode(SosAlertCodec.Queued(alert, tappedAtMs = 1L, retryIndex = 3))
        assertNull(SosAlertCodec.decode(old)!!.tap)
    }
}
