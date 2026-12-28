package com.familyshield.agent.sos

import com.familyshield.agent.network.dto.AlertDto
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * #1507 (S2, child 1499, 4 Dec): the durable copy of a queued SOS must come back byte-for-byte the
 * alert the child's tap built — same dedupe key, same metadata, same retry index. Faults caught:
 * dropping the type tag (a `retryIndex` becomes a String and the codec rejects the record), losing a
 * value that contains the separator, and a decode that guesses at a malformed field instead of
 * failing closed.
 */
class SosPendingRecordTest {

    private fun alert(
        title: String = "SOS from Pixel",
        body: String = "Your child pressed the SOS button",
    ) = AlertDto(
        childId = "child-1",
        deviceId = "dev-1",
        severity = "critical",
        category = "sos",
        title = title,
        body = body,
        metadata = mapOf("deviceId" to "dev-1", "tappedAt" to "2026-12-04T14:33:17Z"),
        dedupeKey = "sos:com.familyshield.agent:1796123597000",
    )

    @Test
    fun `a queued SOS survives the trip through storage unchanged`() {
        val queued = SosAlertCodec.Queued(alert = alert(), tappedAtMs = 1_796_123_597_000L, retryIndex = 3)

        val decoded = SosAlertCodec.decode(SosPendingRecord.decode(SosPendingRecord.encode(SosAlertCodec.encode(queued))))

        assertEquals(queued, decoded)
    }

    @Test
    fun `types survive - the retry index stays an Int and the tap time a Long`() {
        val stored = SosPendingRecord.encode(SosAlertCodec.encode(
            SosAlertCodec.Queued(alert = alert(), tappedAtMs = 42L, retryIndex = 7),
        ))
        val values = SosPendingRecord.decode(stored)

        assertEquals(7, values[SosAlertCodec.KEY_RETRY_INDEX])
        assertEquals(42L, values[SosAlertCodec.KEY_TAPPED_AT_MS])
        assertEquals("sos:com.familyshield.agent:1796123597000", values[SosAlertCodec.KEY_DEDUPE])
    }

    @Test
    fun `a title with commas, dots and newlines is not split by the storage format`() {
        // The separator is a control character, so ordinary punctuation is data, not structure.
        val fancy = "Ali, Sara. \"Help\"\nline two"
        val queued = SosAlertCodec.Queued(alert = alert(title = fancy), tappedAtMs = 1L, retryIndex = 0)

        val decoded = SosAlertCodec.decode(SosPendingRecord.decode(SosPendingRecord.encode(SosAlertCodec.encode(queued))))

        assertEquals(fancy, decoded?.alert?.title)
    }

    @Test
    fun `a field without a type tag is dropped, never guessed at`() {
        val stored = mapOf(
            SosAlertCodec.KEY_SEVERITY to "critical", // no tag: unreadable
            SosAlertCodec.KEY_CATEGORY to "s${SosPendingRecord.SEP}sos",
            SosAlertCodec.KEY_TITLE to "s${SosPendingRecord.SEP}title",
            SosAlertCodec.KEY_BODY to "s${SosPendingRecord.SEP}body",
            SosAlertCodec.KEY_DEDUPE to "s${SosPendingRecord.SEP}sos:d:1",
            SosAlertCodec.KEY_TAPPED_AT_MS to "l${SosPendingRecord.SEP}1",
        )

        // severity is required by the codec, so a tagless field fails closed instead of producing an alert.
        assertNull(SosAlertCodec.decode(SosPendingRecord.decode(stored)))
    }

    @Test
    fun `two taps on one phone keep separate field slots`() {
        // `sos:dev:1` must not share a prefix with `sos:dev:12`: the trailing separator is what
        // stops the shorter key from matching the longer one's fields.
        val onePrefix = SosPendingRecord.fieldKey("sos:dev:1", "")
        assertTrue(SosPendingRecord.fieldKey("sos:dev:1", "title").startsWith(onePrefix))
        assertFalse(SosPendingRecord.fieldKey("sos:dev:12", "title").startsWith(onePrefix))
    }
}
