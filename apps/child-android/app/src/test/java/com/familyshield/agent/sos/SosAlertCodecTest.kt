package com.familyshield.agent.sos

import com.familyshield.agent.network.dto.AlertDto
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * #1507: the queued SOS must post the very AlertDto the tap built. Faults caught: a lost dedupeKey (a retry would
 * page twice), dropped location keys, a reset tap time (the day-long cap would never end), or a half-built alert
 * being posted from bad input.
 */
class SosAlertCodecTest {

    private val alert = AlertDto(
        childId = "child-1",
        deviceId = "dev-1",
        severity = "critical",
        category = "sos",
        title = "SOS from Pixel",
        body = "Your child pressed the SOS button",
        metadata = mapOf("deviceId" to "dev-1", "lat" to "25.2", "lng" to "55.3"),
        dedupeKey = "sos:dev-1:1798000000000",
    )

    @Test
    fun `round trip keeps every field, the key and the tap time`() {
        val queued = SosAlertCodec.Queued(alert, tappedAtMs = 1_798_000_000_000L, retryIndex = 4)
        val decoded = SosAlertCodec.decode(SosAlertCodec.encode(queued))
        assertEquals(queued, decoded)
    }

    @Test
    fun `missing child and device ids survive as null`() {
        val bare = alert.copy(childId = null, deviceId = null, metadata = emptyMap())
        val queued = SosAlertCodec.Queued(bare, tappedAtMs = 7L, retryIndex = 0)
        assertEquals(queued, SosAlertCodec.decode(SosAlertCodec.encode(queued)))
    }

    @Test
    fun `input without a dedupe key or tap time is not a queued SOS`() {
        val full = SosAlertCodec.encode(SosAlertCodec.Queued(alert, 7L, 0))
        assertNull(SosAlertCodec.decode(full - SosAlertCodec.KEY_DEDUPE))
        assertNull(SosAlertCodec.decode(full - SosAlertCodec.KEY_TAPPED_AT_MS))
        assertNull(SosAlertCodec.decode(full - SosAlertCodec.KEY_CATEGORY))
        assertNull(SosAlertCodec.decode(emptyMap()))
    }
}
