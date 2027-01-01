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

    // Mutants: redact the whole text; let the error out.
    @Test
    fun `a very long text or a failing redaction does not hold up the harvest`() {
        val lengths = mutableListOf<Int>()
        val counting = { text: String -> lengths += text.length; text }
        for (raw in listOf("a".repeat(40_000), "7".repeat(40_000), "word ".repeat(8_000))) {
            assertNotNull("still checked", CommsSmsScanPolicy.redactAndBound(raw, redact = counting))
        }
        assertEquals(3, lengths.size)
        assertTrue("looked at $lengths", lengths.all { it in 1..SmsPreviewPolicy.MAX_LOOKED_AT })
        assertEquals("[phone]", CommsSmsScanPolicy.redactAndBound("7".repeat(40_000)))
        assertNull(CommsSmsScanPolicy.redactAndBound("call 482913") { throw IllegalStateException("pattern engine") })
        assertNull(CommsSmsScanPolicy.redactAndBound("call 482913") { throw StackOverflowError() })
        assertEquals("See you at 5", CommsSmsScanPolicy.redactAndBound("See you at 5"))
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

    @Test
    fun `reused rowId with same sender and same body produces distinct occurrenceId while OUTBOX-to-SENT still dedupes (#1505)`() {
        // Mutant: omitting timestampMs (DATE) or threadId from occurrenceId when rowId > 0 makes
        // message1 and reusedSameBody collide, silently dropping the second SMS in both Insights
        // and SocialScanQueue; keying occurrenceId by smsType breaks OUTBOX->SENT Insights dedupe.
        val address = "+971501234567"
        val body = "meet me behind the school"
        val t1 = 1_700_000_001_000L
        val t2 = 1_700_000_061_000L

        // 1. Reused _id with same sender, same body, same thread, newer DATE -> MUST be distinct.
        val first = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 70L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
            address = address,
            rawBody = body,
            timestampMs = t1,
            threadId = 5L,
        )!!
        val reusedSameBodyNewDate = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 70L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
            address = address,
            rawBody = body,
            timestampMs = t2,
            threadId = 5L,
        )!!
        assertTrue(
            "reused _id with same sender+body at a newer DATE must yield a distinct occurrenceId",
            first.occurrenceId != reusedSameBodyNewDate.occurrenceId,
        )
        assertFalse("occurrenceId must never contain raw phone number", reusedSameBodyNewDate.occurrenceId.contains("971501234567"))
        assertFalse("occurrenceId must never contain raw body", reusedSameBodyNewDate.occurrenceId.contains("behind the school"))

        // Even without threadId (-1L fallback), newer DATE alone must distinguish reused _id + same body.
        assertTrue(
            "reused _id without threadId must still distinguish newer DATE",
            CommsSmsScanPolicy.occurrenceId(70L, t1, address, body) !=
                CommsSmsScanPolicy.occurrenceId(70L, t2, address, body),
        )

        // Even at an identical DATE, a recreated thread (new thread_id) must distinguish reused _id + same body.
        val reusedSameDateNewThread = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 70L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
            address = address,
            rawBody = body,
            timestampMs = t1,
            threadId = 6L,
        )!!
        assertTrue(
            "reused _id in a new thread_id must yield a distinct occurrenceId even with same DATE",
            first.occurrenceId != reusedSameDateNewThread.occurrenceId,
        )

        // ScanDedupeTracker admits both the original and the reused-_id message, then dedupes re-read.
        val tracker = ScanDedupeTracker()
        assertTrue(tracker.canEnqueue(first.app, first.contact, first.text, t1, first.source, first.occurrenceId))
        tracker.record(first.app, first.contact, first.text, t1, first.source, first.occurrenceId)
        assertTrue(
            "reused _id with same body must NOT be dropped by ScanDedupeTracker",
            tracker.canEnqueue(
                reusedSameBodyNewDate.app,
                reusedSameBodyNewDate.contact,
                reusedSameBodyNewDate.text,
                t2,
                reusedSameBodyNewDate.source,
                reusedSameBodyNewDate.occurrenceId,
            ),
        )
        tracker.record(
            reusedSameBodyNewDate.app,
            reusedSameBodyNewDate.contact,
            reusedSameBodyNewDate.text,
            t2,
            reusedSameBodyNewDate.source,
            reusedSameBodyNewDate.occurrenceId,
        )
        assertFalse(
            "re-reading the reused-_id message must dedupe and never alert twice",
            tracker.canEnqueue(
                reusedSameBodyNewDate.app,
                reusedSameBodyNewDate.contact,
                reusedSameBodyNewDate.text,
                t2 + 1_000L,
                reusedSameBodyNewDate.source,
                reusedSameBodyNewDate.occurrenceId,
            ),
        )

        // 2. Control: OUTBOX -> SENT keeps identical (_id, thread_id, date, address, body),
        // so Insights dedupeKey matches across the transition and SENT is admitted once.
        val outboxInsightsKey = CommsSmsScanPolicy.occurrenceId(88L, t1, address, body, threadId = 9L)
        assertNull(
            CommsSmsScanPolicy.decide(
                captureCallSmsEnabled = true,
                consentPaused = false,
                monitoringEnabled = true,
                rowId = 88L,
                smsType = CommsSmsScanPolicy.SMS_TYPE_OUTBOX,
                address = address,
                rawBody = body,
                timestampMs = t1,
                threadId = 9L,
            ),
        )
        val sentAfterOutbox = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 88L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_SENT,
            address = address,
            rawBody = body,
            timestampMs = t1,
            threadId = 9L,
        )!!
        assertEquals(
            "OUTBOX -> SENT with unchanged provider identity must keep identical occurrenceId",
            outboxInsightsKey,
            sentAfterOutbox.occurrenceId,
        )
    }

    @Test
    fun `isServiceSenderAddress classifies raw SMS addresses without guessing from display names (#1575)`() {
        // Mutant: returning null/false for mixed-case alphanumeric IDs ("TelcoOne") breaks service classification;
        // returning true for 7+ digit phone numbers or email-to-SMS addresses ("@") wrongly treats people as services.
        // Alphanumeric sender IDs (mixed case, uppercase, hyphenated, letters+digits) -> true
        assertEquals(true, CommsSmsScanPolicy.isServiceSenderAddress("TelcoOne"))
        assertEquals(true, CommsSmsScanPolicy.isServiceSenderAddress("CarrierTwo"))
        assertEquals(true, CommsSmsScanPolicy.isServiceSenderAddress("MOBILECO"))
        assertEquals(true, CommsSmsScanPolicy.isServiceSenderAddress("PARCEL123"))
        assertEquals(true, CommsSmsScanPolicy.isServiceSenderAddress("BANK-SMS"))
        assertEquals(true, CommsSmsScanPolicy.isServiceSenderAddress("Carrier Info"))

        // Short codes (1–6 digits, no letters) -> true
        assertEquals(true, CommsSmsScanPolicy.isServiceSenderAddress("111"))
        assertEquals(true, CommsSmsScanPolicy.isServiceSenderAddress("1234"))
        assertEquals(true, CommsSmsScanPolicy.isServiceSenderAddress("88888"))
        assertEquals(true, CommsSmsScanPolicy.isServiceSenderAddress("123456"))

        // Private phone numbers (7+ digits, formatted or E.164) -> false
        assertEquals(false, CommsSmsScanPolicy.isServiceSenderAddress("1234567"))
        assertEquals(false, CommsSmsScanPolicy.isServiceSenderAddress("39001234"))
        assertEquals(false, CommsSmsScanPolicy.isServiceSenderAddress("+97455123456"))
        assertEquals(false, CommsSmsScanPolicy.isServiceSenderAddress("+1 (555) 123-4567"))
        assertEquals(false, CommsSmsScanPolicy.isServiceSenderAddress("050-123-4567"))

        // Email-to-SMS addresses ("@") -> null ("not known", never treated as a service)
        assertNull(CommsSmsScanPolicy.isServiceSenderAddress("someone@example.invalid"))
        assertNull(CommsSmsScanPolicy.isServiceSenderAddress("A@B.CO"))

        // Blank or punctuation-only -> null (omitted on wire)
        assertNull(CommsSmsScanPolicy.isServiceSenderAddress(null))
        assertNull(CommsSmsScanPolicy.isServiceSenderAddress(""))
        assertNull(CommsSmsScanPolicy.isServiceSenderAddress("   "))
        assertNull(CommsSmsScanPolicy.isServiceSenderAddress("---"))

        // End-to-end through decide(): mixed-case operator sets senderIsService=true, private phone sets false, email sets null.
        val operatorSms = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 91L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
            address = "TelcoOne",
            rawBody = "Your prepaid balance is low.",
            timestampMs = 1_700_000_009_000L,
        )!!
        assertEquals(true, operatorSms.senderIsService)

        val personSms = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 92L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
            address = "+97455123456",
            rawBody = "See you after school",
            timestampMs = 1_700_000_010_000L,
        )!!
        assertEquals(false, personSms.senderIsService)

        val emailSms = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = 93L,
            smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
            address = "sender@example.invalid",
            rawBody = "Leave me alone",
            timestampMs = 1_700_000_011_000L,
        )!!
        assertNull(emailSms.senderIsService)
    }
}
