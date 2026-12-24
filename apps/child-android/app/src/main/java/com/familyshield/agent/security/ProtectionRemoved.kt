package com.familyshield.agent.security

import com.familyshield.agent.network.dto.ProtectionRemovedDto
import java.io.IOException
import java.time.Instant
import retrofit2.HttpException

/**
 * Queued PIN-authorized protection-removal notice bound to the exact enrolment that authorized it.
 * All three fields are required; any missing or blank value fails closed (not dispatched).
 */
data class PendingProtectionRemoved(
    val atMs: Long,
    val enrollmentKey: String,
    val deviceId: String,
)

/**
 * Pure policy and once-only dispatcher for `#1419` (`POST /v1/devices/:id/protection-removed`),
 * free of Android framework types so every security condition, enrolment-binding check, offline
 * retry, and permanent-error path is tested deterministically on the JVM.
 */
object ProtectionRemovedPolicy {

    /** Exact literal accepted by `services/api/src/routes/devices.ts` (#1422). */
    const val REASON_PARENT_PIN: String = "parent_pin"

    /**
     * #1419 + Ahmed R3 security condition (#1422 7351921666 / K31 7352033791):
     * notify the server ONLY when Device Admin was disabled inside a sanctioned window that was
     * explicitly opened by a verified parent PIN (`pinVerified == true`) **and** a parent PIN is
     * currently configured. Never send on the no-PIN path, automated unlink, or unsanctioned tamper.
     */
    fun shouldNotifyServer(
        outcome: AdminDisabledOutcome,
        pinConfigured: Boolean,
        pinVerified: Boolean,
    ): Boolean =
        outcome.notifiesServerProtectionRemoved && pinConfigured && pinVerified

    /** Formats an epoch-millisecond instant as ISO-8601 UTC (`...Z`) matching Zod `z.string().datetime()`. */
    fun formatIsoUtc(atMs: Long): String = Instant.ofEpochMilli(atMs).toString()

    /** Builds the exact `#1422` wire payload for a PIN-authorized removal at [atMs]. */
    fun buildPayload(atMs: Long): ProtectionRemovedDto = ProtectionRemovedDto(
        reason = REASON_PARENT_PIN,
        at = formatIsoUtc(atMs),
    )

    /**
     * Retry classification agreed with K31 (#1419 7349485053):
     * - `408`, `428` (consent paused), `429`, `5xx` -> retry and keep pending.
     * - `400`, `401`, `403`, `404` (or other permanent 4xx) -> stop retrying and clear pending
     *   (never clearing the local `adminRemovedByParent` flag).
     */
    fun isRetryableHttpStatus(code: Int): Boolean =
        code == 408 || code == 428 || code == 429 || code >= 500
}

/** Result of one [ProtectionRemovedDispatcher.dispatch] execution. */
enum class ProtectionRemovedDispatchOutcome {
    /** Delivered to server and marked sent (pending cleared). */
    SENT,
    /** No pending event or this instant was already delivered — 0 HTTP calls made. */
    ALREADY_DONE,
    /** Device is not paired or has no device id / enrolment key — pending cleared, 0 HTTP calls. */
    DROP_NOT_PAIRED,
    /** Queued event belongs to a different enrolment than the active pairing — pending cleared, 0 HTTP calls. */
    DROP_ENROLLMENT_MISMATCH,
    /** Parent PIN is not configured — pending cleared, 0 HTTP calls (Ahmed R3 condition). */
    DROP_PIN_NOT_CONFIGURED,
    /** Device Admin is already active again — pending cleared, 0 HTTP calls. */
    DROP_ADMIN_REENABLED,
    /** Transient network/server/consent failure — pending preserved for WorkManager retry. */
    RETRY,
    /** Permanent 4xx rejection (400/401/403/404) — pending cleared, stop retrying. */
    PERMANENT_FAILURE,
}

/**
 * Pure once-only sender shared by [ProtectionRemovedWorker] and JVM tests.
 *
 * Guarantees:
 * - Reads ONLY the persisted pending record (no revival fallback when cleared).
 * - Verifies immediately before sending that current `deviceId` AND durable `enrollmentKey` match
 *   the originating enrolment stored with the pending event; any mismatch clears and drops with 0 calls.
 * - Sent at most once per removal instant (`sentAtMs >= pending.atMs` short-circuits with 0 calls).
 * - Preserves pending state across offline (`IOException`) and retryable HTTP (`408/428/429/5xx`)
 *   failures so WorkManager retries until the server returns `204`.
 * - Drops cleanly without sending if unpaired, if no parent PIN is configured, or if Device Admin
 *   was already re-enabled while offline.
 * - Never touches `adminRemovedByParent` on any outcome (including `400`/`404`).
 */
class ProtectionRemovedDispatcher(
    private val readPending: () -> PendingProtectionRemoved?,
    private val clearPendingIfMatches: (PendingProtectionRemoved) -> Boolean,
    private val readLastSentAtMs: () -> Long,
    private val recordSentAndClearIfMatches: (PendingProtectionRemoved) -> Boolean,
    private val isPaired: suspend () -> Boolean,
    private val readDeviceId: suspend () -> String?,
    private val readEnrollmentKey: suspend () -> String?,
    private val isPinConfigured: () -> Boolean,
    private val isAdminActive: () -> Boolean,
) {
    suspend fun dispatch(
        post: suspend (deviceId: String, payload: ProtectionRemovedDto) -> Unit,
    ): ProtectionRemovedDispatchOutcome {
        val pending = readPending() ?: return ProtectionRemovedDispatchOutcome.ALREADY_DONE
        val pendingDeviceId = pending.deviceId.trim()
        val pendingEnrollmentKey = pending.enrollmentKey.trim()
        if (pending.atMs <= 0L || pendingDeviceId.isEmpty() || pendingEnrollmentKey.isEmpty()) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.ALREADY_DONE
        }
        if (readLastSentAtMs() >= pending.atMs) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.ALREADY_DONE
        }
        if (!isPinConfigured()) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.DROP_PIN_NOT_CONFIGURED
        }
        if (isAdminActive()) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.DROP_ADMIN_REENABLED
        }
        if (!isPaired()) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.DROP_NOT_PAIRED
        }
        val currentDeviceId = readDeviceId()?.trim()
        val currentEnrollmentKey = readEnrollmentKey()?.trim()
        if (currentDeviceId.isNullOrEmpty() || currentEnrollmentKey.isNullOrEmpty()) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.DROP_NOT_PAIRED
        }
        if (currentDeviceId != pendingDeviceId || currentEnrollmentKey != pendingEnrollmentKey) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.DROP_ENROLLMENT_MISMATCH
        }
        return try {
            post(currentDeviceId, ProtectionRemovedPolicy.buildPayload(pending.atMs))
            recordSentAndClearIfMatches(pending)
            ProtectionRemovedDispatchOutcome.SENT
        } catch (e: HttpException) {
            if (ProtectionRemovedPolicy.isRetryableHttpStatus(e.code())) {
                ProtectionRemovedDispatchOutcome.RETRY
            } else {
                clearPendingIfMatches(pending)
                ProtectionRemovedDispatchOutcome.PERMANENT_FAILURE
            }
        } catch (_: IOException) {
            ProtectionRemovedDispatchOutcome.RETRY
        }
    }
}
