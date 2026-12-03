package com.familyshield.agent.comms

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
    )

    /** Sent and received SMS rows are scanned; drafts and failed rows are never scanned. */
    fun isScannableType(smsType: Int): Boolean =
        smsType == SMS_TYPE_INBOX ||
            smsType == SMS_TYPE_SENT ||
            smsType == SMS_TYPE_OUTBOX ||
            smsType == SMS_TYPE_QUEUED

    /** Trimmed phone number / sender label shown alongside the SMS, or null when absent. */
    fun contactLabel(address: String?): String? = address?.trim()?.takeIf { it.isNotEmpty() }

    /**
     * Stable opaque occurrence id keyed on `Telephony.Sms._ID` when available so a single SMS row
     * transitioning `OUTBOX -> SENT` or re-observed within the dedupe window is never scanned twice,
     * while two distinct SMS rows with identical harmful text each get scanned.
     *
     * When `rowId <= 0`, hashes the normalized address (never storing a raw phone number in durable
     * occurrence keys).
     */
    fun occurrenceId(rowId: Long, timestampMs: Long, address: String?): String =
        if (rowId > 0L) "sms:$rowId" else "sms:ts:$timestampMs:${hashAddress(contactLabel(address))}"

    private fun hashAddress(address: String?): String {
        if (address.isNullOrEmpty()) return "none"
        val digest = java.security.MessageDigest.getInstance("SHA-256")
            .digest(address.toByteArray(Charsets.UTF_8))
        return buildString(16) {
            for (i in 0 until 8) {
                val v = digest[i].toInt() and 0xff
                append("0123456789abcdef"[v ushr 4])
                append("0123456789abcdef"[v and 0x0f])
            }
        }
    }

    /** Redacts PII with [TextRedaction] and caps the result to [MAX_SCAN_TEXT_UTF8_BYTES] UTF-8 bytes. */
    fun redactAndBound(rawBody: String?, maxUtf8Bytes: Int = MAX_SCAN_TEXT_UTF8_BYTES): String? {
        val trimmed = rawBody?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val redacted = TextRedaction.redact(trimmed).trim().takeIf { it.isNotEmpty() } ?: return null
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
            occurrenceId = occurrenceId(rowId, timestampMs, address),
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
