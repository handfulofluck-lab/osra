package com.familyshield.agent.comms

import com.familyshield.agent.social.Direction
import com.familyshield.agent.social.ScanQueuePolicy
import com.familyshield.agent.social.TextRedaction

/**
 * #1435: pure policy deciding whether a harvested SMS row (full flavor only, ADR-0021) becomes a
 * social AI scan candidate. Kept Android-free so the policy, redaction, UTF-8 bounding, consent
 * gate, parent-switch gate, and dedupe identity are JVM-tested directly.
 */
object CommsSmsScanPolicy {

    /** Canonical socialMonitoring / `/v1/social/scan` app key for SMS (#1435). */
    const val APP_KEY: String = "sms"

    /** Explicit wire `source` for SMS scans (distinct from accessibility `screen` and `notification`). */
    const val SOURCE: String = ScanQueuePolicy.SOURCE_SMS

    /** Cleanly under the server's 1024-byte UTF-8 staging analyzer limit. */
    const val MAX_SCAN_TEXT_UTF8_BYTES: Int = 1000

    // Android Telephony.Sms.MESSAGE_TYPE_* constants (mirrored here to stay Android-free on JVM).
    const val SMS_TYPE_INBOX: Int = 1
    const val SMS_TYPE_SENT: Int = 2
    const val SMS_TYPE_DRAFT: Int = 3
    const val SMS_TYPE_OUTBOX: Int = 4
    const val SMS_TYPE_FAILED: Int = 5
    const val SMS_TYPE_QUEUED: Int = 6

    data class ScanCandidate(
        val app: String,
        val contact: String?,
        val text: String,
        val source: String,
        val occurrenceId: String,
        val timestampMs: Long = 0L,
        val direction: Direction = Direction.UNKNOWN,
        /** #1575: true when the raw SMS address is alphanumeric or <= 6 digits, false for a 7+ digit phone number, null when blank/unusable. */
        val senderIsService: Boolean? = null,
    )

    /**
     * #1435 (Codex & Ahmed osra-security#113): only completed sent (`SENT`) and received (`INBOX`)
     * SMS rows are scanned. Drafts, failed rows, and intermediate `OUTBOX`/`QUEUED` rows are never
     * scanned while incomplete; `CommsLogger` records pending/failed outbound row IDs in a bounded
     * durable watch set so any row that later transitions to `SENT` (even after retry or >10 min
     * with an unchanged `DATE`) is admitted once to both Insights and scanning.
     */
    fun isScannableType(smsType: Int): Boolean =
        smsType == SMS_TYPE_INBOX || smsType == SMS_TYPE_SENT

    /** True for incomplete outbound states (`OUTBOX`, `QUEUED`, `FAILED`) watched by `_ID` until `SENT` or gone. */
    fun isWatchableOutboundType(smsType: Int): Boolean =
        smsType == SMS_TYPE_OUTBOX || smsType == SMS_TYPE_QUEUED || smsType == SMS_TYPE_FAILED

    /** Max age a pending/failed outbound SMS row ID stays watched before expiry (7 days). */
    const val PENDING_OUTBOUND_TTL_MS: Long = 7L * 24 * 60 * 60_000L

    /** Max concurrent pending/failed outbound SMS row IDs tracked in the durable watch set. */
    const val MAX_PENDING_OUTBOUND_WATCH: Int = 100

    /** Trimmed phone number / sender label shown alongside the SMS, or null when absent. */
    fun contactLabel(address: String?): String? = address?.trim()?.takeIf { it.isNotEmpty() }

    /**
     * #1575: classifies the raw SMS `Telephony.Sms.ADDRESS` (never a contact display name) as a
     * service/operator sender (`true`), a private phone number (`false`), or unknown (`null`).
     *
     * - Contains `@` (e.g. email-to-SMS gateway `someone@example.invalid`) -> `null` ("not known"),
     *   because a person can send messages through an email-to-SMS gateway.
     * - Contains any letter (e.g. "TelcoOne", "CarrierTwo", "MOBILECO", "PARCEL123", "BANK-SMS") -> `true`.
     * - Digits-only/formatted numeric address with 1–6 digits (short code) -> `true`.
     * - Numeric address with 7+ digits (private phone number) -> `false`.
     * - Blank or no letters/digits -> `null` (omitted on wire; server falls back cleanly).
     */
    fun isServiceSenderAddress(address: String?): Boolean? {
        val trimmed = address?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        if (trimmed.contains('@')) return null
        if (trimmed.any { it.isLetter() }) return true
        val digits = trimmed.count { it.isDigit() }
        if (digits == 0) return null
        return digits <= 6
    }

    /**
     * Stable opaque occurrence id combining `Telephony.Sms._ID` (when positive), provider-side
     * discriminators (`Telephony.Sms.THREAD_ID` when non-negative and `Telephony.Sms.DATE`), and a
     * SHA-256 digest of the normalized address and raw body (Ahmed osra-security#113 Finding 2;
     * #1505 / R-1457-1):
     * - Re-reading the same SMS row (crash retry or `OUTBOX -> SENT`, where Android's
     *   `Telephony.Sms.moveMessageToFolder` preserves `_id`, `thread_id`, and `date`) yields the
     *   identical key so Insights never duplicates and alerts never fire twice.
     * - A new SMS reusing a deleted `_id` in Android's non-AUTOINCREMENT `sms` table — even from
     *   the same sender with the exact same body — carries a new `date` (and/or `thread_id`) and
     *   yields a distinct key so neither Insights nor AI scanning drops the new message.
     * - Never stores raw phone numbers or message bodies in the durable occurrence ledger.
     */
    fun occurrenceId(
        rowId: Long,
        timestampMs: Long,
        address: String?,
        rawBody: String = "",
        threadId: Long = -1L,
    ): String {
        val digest = contentDigest(contactLabel(address), rawBody)
        return if (rowId > 0L) {
            if (threadId >= 0L) {
                "sms:$rowId:$threadId:$timestampMs:$digest"
            } else {
                "sms:$rowId:$timestampMs:$digest"
            }
        } else {
            if (threadId >= 0L) {
                "sms:ts:$threadId:$timestampMs:$digest"
            } else {
                "sms:ts:$timestampMs:$digest"
            }
        }
    }

    private fun contentDigest(address: String?, rawBody: String): String {
        val payload = "${address.orEmpty()}\u0000$rawBody"
        val digest = java.security.MessageDigest.getInstance("SHA-256")
            .digest(payload.toByteArray(Charsets.UTF_8))
        return buildString(16) {
            for (i in 0 until 8) {
                val v = digest[i].toInt() and 0xff
                append("0123456789abcdef"[v ushr 4])
                append("0123456789abcdef"[v and 0x0f])
            }
        }
    }

    /**
     * Redacts PII with [TextRedaction] and caps the result to [MAX_SCAN_TEXT_UTF8_BYTES] UTF-8 bytes.
     *
     * Only the beginning is redacted ([SmsPreviewPolicy.MAX_LOOKED_AT]). If redacting fails, this text is not checked:
     * the raw one never leaves.
     */
    fun redactAndBound(
        rawBody: String?,
        maxUtf8Bytes: Int = MAX_SCAN_TEXT_UTF8_BYTES,
        redact: (String) -> String = TextRedaction::redact,
    ): String? {
        val trimmed = rawBody?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        // One long word has no safe place to stop, and it must still be checked.
        val lookedAt = SmsPreviewPolicy.beginning(trimmed).ifBlank { trimmed.take(SmsPreviewPolicy.MAX_LOOKED_AT) }
        val redacted = try {
            redact(lookedAt)
        } catch (_: Exception) {
            return null
        } catch (_: StackOverflowError) {
            return null
        }.trim().takeIf { it.isNotEmpty() } ?: return null
        return truncateUtf8(redacted, maxUtf8Bytes).trim().takeIf { it.isNotEmpty() }
    }

    /**
     * Evaluates all gates for one SMS row:
     * 1. Full flavor only (`BuildConfig.CAPTURE_CALL_SMS`, ADR-0021)
     * 2. Active parental consent (`!consentPaused`, ADR-0008 §3)
     * 3. Parent's per-app switch (`rules.socialMonitoringEnabled("sms")`)
     * 4. Sent or received SMS row (never drafts or failed messages)
     * 5. Non-blank redacted text bounded to [MAX_SCAN_TEXT_UTF8_BYTES]
     */
    fun decide(
        captureCallSmsEnabled: Boolean,
        consentPaused: Boolean,
        monitoringEnabled: Boolean,
        rowId: Long,
        smsType: Int,
        address: String?,
        rawBody: String?,
        timestampMs: Long,
        threadId: Long = -1L,
    ): ScanCandidate? {
        if (!captureCallSmsEnabled) return null
        if (consentPaused) return null
        if (!monitoringEnabled) return null
        if (!isScannableType(smsType)) return null
        val text = redactAndBound(rawBody) ?: return null
        return ScanCandidate(
            app = APP_KEY,
            contact = contactLabel(address),
            text = text,
            source = SOURCE,
            occurrenceId = occurrenceId(rowId, timestampMs, address, rawBody ?: "", threadId),
            timestampMs = timestampMs,
            direction = when (smsType) {
                SMS_TYPE_INBOX -> Direction.INBOUND
                SMS_TYPE_SENT -> Direction.OUTBOUND
                else -> Direction.UNKNOWN
            },
            senderIsService = isServiceSenderAddress(address),
        )
    }

    /** Truncates [text] to at most [maxBytes] UTF-8 bytes without splitting any Unicode code point. */
    internal fun truncateUtf8(text: String, maxBytes: Int): String {
        if (maxBytes <= 0) return ""
        if (text.toByteArray(Charsets.UTF_8).size <= maxBytes) return text
        var bytes = 0
        var i = 0
        while (i < text.length) {
            val cp = Character.codePointAt(text, i)
            val charLen = Character.charCount(cp)
            val cpBytes = when {
                cp <= 0x7F -> 1
                cp <= 0x7FF -> 2
                cp <= 0xFFFF -> 3
                else -> 4
            }
            if (bytes + cpBytes > maxBytes) break
            bytes += cpBytes
            i += charLen
        }
        return text.substring(0, i)
    }
}
