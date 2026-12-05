package com.familyshield.agent.comms

import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.social.Direction
import com.familyshield.agent.social.ScanDedupeTracker
import com.familyshield.agent.social.ScanQueuePolicy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1435: pure-JVM tests for [CommsSmsScanPolicy] and its integration with [ScanDedupeTracker]
 * and [RuleRepository.socialMonitoringEnabled].
 */
class CommsSmsScanPolicyTest {

    @Test
    fun `received and sent SMS produce scan candidates with app sms, source sms, and contact number label`() {
        // Mutant: filtering out INBOX or SENT drops received or sent SMS before SocialScanQueue.
        val incoming = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 41L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
            address = " +971501234567 ",
            rawBody = "nobody wants you here",
            timestampMs = 1_700_000_000_000L,
        )
        assertNotNull(incoming)
        assertEquals("sms", incoming!!.app)
        assertEquals(ScanQueuePolicy.SOURCE_SMS, incoming.source)
        assertEquals("+971501234567", incoming.contact)
        assertEquals("nobody wants you here", incoming.text)
        assertEquals(Direction.INBOUND, incoming.direction)
        assertTrue(incoming.occurrenceId.startsWith("sms:41:"))
        assertEquals(
            CommsSmsScanPolicy.occurrenceId(41L, 1_700_000_000_000L, "+971501234567", "nobody wants you here"),
            incoming.occurrenceId,
        )

        val outgoing = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 42L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_SENT,
            address = "+971509876543",
            rawBody = "you are a loser",
            timestampMs = 1_700_000_001_000L,
        )
        assertNotNull(outgoing)
        assertEquals("sms", outgoing!!.app)
        assertEquals(ScanQueuePolicy.SOURCE_SMS, outgoing.source)
        assertEquals("+971509876543", outgoing.contact)
        assertEquals("you are a loser", outgoing.text)
        assertEquals(Direction.OUTBOUND, outgoing.direction)
        assertTrue(outgoing.occurrenceId.startsWith("sms:42:"))
        assertEquals(
            CommsSmsScanPolicy.occurrenceId(42L, 1_700_000_001_000L, "+971509876543", "you are a loser"),
            outgoing.occurrenceId,
        )
    }

    @Test
    fun `preserves full SMS text past 120-char Insights preview, redacts PII, and bounds UTF-8 bytes cleanly`() {
        // Mutant: passing bodyPreview (120 chars) drops harmful text after char 120; omitting TextRedaction leaks phone/email.
        val prefix = "a".repeat(130)
        val body = "$prefix call me at +971-50-123-4567 or test@example.com — kill yourself"
        val candidate = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 50L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
            address = "+971501112222",
            rawBody = body,
            timestampMs = 1_700_000_002_000L,
        )
        assertNotNull(candidate)
        assertTrue("harmful text beyond char 120 must survive", candidate!!.text.contains("kill yourself"))
        assertTrue("phone number inside body must be redacted", candidate.text.contains("[phone]"))
        assertTrue("email inside body must be redacted", candidate.text.contains("[email]"))
        assertFalse("raw email must not leave device", candidate.text.contains("test@example.com"))

        // Multi-byte Arabic + emoji body exceeding 1000 UTF-8 bytes must truncate without splitting code points.
        val longArabicEmoji = "مرحبا🙂".repeat(200)
        val bounded = CommsSmsScanPolicy.redactAndBound(longArabicEmoji)
        assertNotNull(bounded)
        assertTrue(bounded!!.toByteArray(Charsets.UTF_8).size <= CommsSmsScanPolicy.MAX_SCAN_TEXT_UTF8_BYTES)
        assertFalse("truncated string must not end on an orphan high surrogate", Character.isHighSurrogate(bounded.last()))
    }

    @Test
    fun `skips drafts and failed rows while deduping OUTBOX-to-SENT transition and scanning distinct rows`() {
        // Mutant: scanning drafts leaks unsent text; keying occurrenceId by smsType would scan OUTBOX+SENT twice.
        assertNull(
            CommsSmsScanPolicy.decide(
                captureCallSmsEnabled = true,
                consentPaused = false,
                monitoringEnabled = true,
                rowId = 60L,
                smsType = CommsSmsScanPolicy.SMS_TYPE_DRAFT,
                address = "+971501234567",
                rawBody = "draft text",
                timestampMs = 1_700_000_003_000L,
            ),
        )
        assertNull(
            CommsSmsScanPolicy.decide(
                captureCallSmsEnabled = true,
                consentPaused = false,
                monitoringEnabled = true,
                rowId = 61L,
                smsType = CommsSmsScanPolicy.SMS_TYPE_FAILED,
                address = "+971501234567",
                rawBody = "failed text",
                timestampMs = 1_700_000_004_000L,
            ),
        )

        // Intermediate OUTBOX and QUEUED rows must NOT be scanned until delivery completes as SENT (Codex osra-security#113).
        assertNull(
            CommsSmsScanPolicy.decide(
                captureCallSmsEnabled = true,
                consentPaused = false,
                monitoringEnabled = true,
                rowId = 70L,
                smsType = CommsSmsScanPolicy.SMS_TYPE_OUTBOX,
                address = "+971501234567",
                rawBody = "you are ugly",
                timestampMs = 1_700_000_005_000L,
            ),
        )
        assertNull(
            CommsSmsScanPolicy.decide(
                captureCallSmsEnabled = true,
                consentPaused = false,
                monitoringEnabled = true,
                rowId = 70L,
                smsType = CommsSmsScanPolicy.SMS_TYPE_QUEUED,
                address = "+971501234567",
                rawBody = "you are ugly",
                timestampMs = 1_700_000_005_500L,
            ),
        )
        assertTrue(CommsSmsScanPolicy.isWatchableOutboundType(CommsSmsScanPolicy.SMS_TYPE_OUTBOX))
        assertTrue(CommsSmsScanPolicy.isWatchableOutboundType(CommsSmsScanPolicy.SMS_TYPE_QUEUED))
        assertTrue(CommsSmsScanPolicy.isWatchableOutboundType(CommsSmsScanPolicy.SMS_TYPE_FAILED))
        assertFalse(CommsSmsScanPolicy.isWatchableOutboundType(CommsSmsScanPolicy.SMS_TYPE_SENT))
        assertFalse(CommsSmsScanPolicy.isWatchableOutboundType(CommsSmsScanPolicy.SMS_TYPE_INBOX))
        assertFalse(CommsSmsScanPolicy.isWatchableOutboundType(CommsSmsScanPolicy.SMS_TYPE_DRAFT))

        val sentRow = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 70L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_SENT,
            address = "+971501234567",
            rawBody = "you are ugly",
            timestampMs = 1_700_000_006_000L,
        )!!
        val sentSameRowReread = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 70L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_SENT,
            address = "+971501234567",
            rawBody = "you are ugly",
            timestampMs = 1_700_000_006_000L,
        )!!
        // Ahmed osra-security#113 Finding 2: Android's SMS table reuses deleted `_id` values.
        // Same rowId with a different message must produce a distinct occurrenceId so both are admitted.
        val reusedIdDifferentMessage = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 70L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
            address = "+971501234567",
            rawBody = "completely different threat",
            timestampMs = 1_700_000_007_000L,
        )!!
        val distinctRowSameText = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 71L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
            address = "+971501234567",
            rawBody = "you are ugly",
            timestampMs = 1_700_000_007_000L,
        )!!

        val tracker = ScanDedupeTracker()
        val now = 1_700_000_010_000L
        assertTrue(tracker.canEnqueue(sentRow.app, sentRow.contact, sentRow.text, now, sentRow.source, sentRow.occurrenceId))
        tracker.record(sentRow.app, sentRow.contact, sentRow.text, now, sentRow.source, sentRow.occurrenceId)

        // Re-reading the exact same row must be deduped.
        assertFalse(
            tracker.canEnqueue(sentSameRowReread.app, sentSameRowReread.contact, sentSameRowReread.text, now + 1_000L, sentSameRowReread.source, sentSameRowReread.occurrenceId),
        )
        // Reusing rowId 70 for a different message must NOT collide.
        assertTrue(
            "same rowId with different body must produce distinct occurrenceId",
            sentRow.occurrenceId != reusedIdDifferentMessage.occurrenceId,
        )
        assertTrue(
            tracker.canEnqueue(
                reusedIdDifferentMessage.app,
                reusedIdDifferentMessage.contact,
                reusedIdDifferentMessage.text,
                now + 1_500L,
                reusedIdDifferentMessage.source,
                reusedIdDifferentMessage.occurrenceId,
            ),
        )
        // A second distinct SMS row with identical text must still be scanned.
        assertTrue(
            tracker.canEnqueue(
                distinctRowSameText.app,
                distinctRowSameText.contact,
                distinctRowSameText.text,
                now + 2_000L,
                distinctRowSameText.source,
                distinctRowSameText.occurrenceId,
            ),
        )
    }

    @Test
    fun `enforces ADR-0021 full-flavor gate, consent pause, and parent sms monitoring switch`() {
        // Mutant: ignoring any of these three gates would scan on Play builds, after consent withdrawal, or when parent turned sms OFF.
        assertNull(
            CommsSmsScanPolicy.decide(
                captureCallSmsEnabled = false,
                consentPaused = false,
                monitoringEnabled = true,
                rowId = 80L,
                smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
                address = "+971501234567",
                rawBody = "harmful",
                timestampMs = 1_700_000_008_000L,
            ),
        )
        assertNull(
            CommsSmsScanPolicy.decide(
                captureCallSmsEnabled = true,
                consentPaused = true,
                monitoringEnabled = true,
                rowId = 81L,
                smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
                address = "+971501234567",
                rawBody = "harmful",
                timestampMs = 1_700_000_009_000L,
            ),
        )
        // osra-security#113 (#1435): sms fails CLOSED on missing key or unsynced rules (null) while other apps keep default ON.
        assertFalse(RuleRepository.socialMonitoringEnabled(null, CommsSmsScanPolicy.APP_KEY))
        assertFalse(RuleRepository.socialMonitoringEnabled(emptyMap(), CommsSmsScanPolicy.APP_KEY))
        assertFalse(RuleRepository.socialMonitoringEnabled(mapOf("sms" to false), CommsSmsScanPolicy.APP_KEY))
        assertTrue(RuleRepository.socialMonitoringEnabled(mapOf("sms" to true), CommsSmsScanPolicy.APP_KEY))
        assertTrue(RuleRepository.socialMonitoringEnabled(null, "whatsapp"))
        for (flags in listOf<Map<String, Boolean>?>(null, emptyMap(), mapOf("sms" to false))) {
            assertNull(
                CommsSmsScanPolicy.decide(
                    captureCallSmsEnabled = true,
                    consentPaused = false,
                    monitoringEnabled = RuleRepository.socialMonitoringEnabled(flags, CommsSmsScanPolicy.APP_KEY),
                    rowId = 82L,
                    smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
                    address = "+971501234567",
                    rawBody = "harmful",
                    timestampMs = 1_700_000_010_000L,
                ),
            )
        }
        // Fallback occurrenceId (non-positive rowId) must never include the raw phone number.
        val fallbackId = CommsSmsScanPolicy.occurrenceId(0L, 1_700_000_010_000L, "+971501234567")
        assertFalse("fallback occurrenceId must not contain raw phone number", fallbackId.contains("971501234567"))
        assertTrue("fallback occurrenceId must be deterministic", fallbackId == CommsSmsScanPolicy.occurrenceId(0L, 1_700_000_010_000L, "+971501234567"))
    }

    @Test
    fun `blank body is skipped and blank address yields null contact`() {
        assertNull(
            CommsSmsScanPolicy.decide(
                captureCallSmsEnabled = true,
                consentPaused = false,
                monitoringEnabled = true,
                rowId = 90L,
                smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
                address = "+971501234567",
                rawBody = "   \n\t ",
                timestampMs = 1_700_000_011_000L,
            ),
        )
        val noAddress = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 91L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
            address = "   ",
            rawBody = "hello there",
            timestampMs = 1_700_000_012_000L,
        )
        assertNotNull(noAddress)
        assertNull(noAddress!!.contact)
    }
}
