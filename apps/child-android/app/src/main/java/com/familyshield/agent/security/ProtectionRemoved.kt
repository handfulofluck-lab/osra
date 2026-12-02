package com.familyshield.agent.security

import com.familyshield.agent.network.dto.ProtectionRemovedDto
import java.io.IOException
import java.time.Instant
import retrofit2.HttpException

/**
 * Pure policy and once-only dispatcher for `#1419` (`POST /v1/devices/:id/protection-removed`),
 * free of Android framework types so every security condition, offline retry, and permanent-error
 * path is tested deterministically on the JVM.
 */
object ProtectionRemovedPolicy {

    /** Exact literal accepted by `services/api/src/routes/devices.ts` (#1422). */
    const val REASON_PARENT_PIN: String = "parent_pin"

    /**
     * #1419 + Ahmed R3 security condition (#1422 7351921666 / K31 7352033791):
     * notify the server ONLY when Device Admin was disabled inside a sanctioned parent-PIN window
     * **and** a parent PIN is actually configured. Never send on the no-PIN path (otherwise a child
     * could silence setup reminders before a PIN is set) and never send on unsanctioned tamper.
     */
    fun shouldNotifyServer(outcome: AdminDisabledOutcome, pinConfigured: Boolean): Boolean =
        outcome.notifiesServerProtectionRemoved && pinConfigured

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
    /** Device is not paired or has no device id — pending cleared, 0 HTTP calls. */
    DROP_NOT_PAIRED,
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
 * - Sent at most once per removal instant (`sentAtMs >= pendingAtMs` short-circuits with 0 calls).
 * - Preserves `pendingAtMs` across offline (`IOException`) and retryable HTTP (`408/428/429/5xx`)
 *   failures so WorkManager retries until the server returns `204`.
 * - Drops cleanly without sending if unpaired, if no parent PIN is configured, or if Device Admin
 *   was already re-enabled while offline.
 * - Never touches `adminRemovedByParent` on any outcome (including `404` for a re-paired device).
 */
class ProtectionRemovedDispatcher(
    private val readPendingAtMs: () -> Long,
    private val clearPending: () -> Unit,
    private val readLastSentAtMs: () -> Long,
    private val recordSentAtMs: (Long) -> Unit,
    private val isPaired: suspend () -> Boolean,
    private val readDeviceId: suspend () -> String?,
    private val isPinConfigured: () -> Boolean,
    private val isAdminActive: () -> Boolean,
) {
    suspend fun dispatch(
        post: suspend (deviceId: String, payload: ProtectionRemovedDto) -> Unit,
    ): ProtectionRemovedDispatchOutcome {
        val pendingAtMs = readPendingAtMs()
        if (pendingAtMs <= 0L) return ProtectionRemovedDispatchOutcome.ALREADY_DONE
        if (readLastSentAtMs() >= pendingAtMs) {
            clearPending()
            return ProtectionRemovedDispatchOutcome.ALREADY_DONE
        }
        if (!isPinConfigured()) {
            clearPending()
            return ProtectionRemovedDispatchOutcome.DROP_PIN_NOT_CONFIGURED
        }
        if (isAdminActive()) {
            clearPending()
            return ProtectionRemovedDispatchOutcome.DROP_ADMIN_REENABLED
        }
        val deviceId = if (isPaired()) readDeviceId()?.trim() else null
        if (deviceId.isNullOrEmpty()) {
            clearPending()
            return ProtectionRemovedDispatchOutcome.DROP_NOT_PAIRED
        }
        return try {
            post(deviceId, ProtectionRemovedPolicy.buildPayload(pendingAtMs))
            recordSentAtMs(pendingAtMs)
            clearPending()
            ProtectionRemovedDispatchOutcome.SENT
        } catch (e: HttpException) {
            if (ProtectionRemovedPolicy.isRetryableHttpStatus(e.code())) {
                ProtectionRemovedDispatchOutcome.RETRY
            } else {
                clearPending()
                ProtectionRemovedDispatchOutcome.PERMANENT_FAILURE
            }
        } catch (_: IOException) {
            ProtectionRemovedDispatchOutcome.RETRY
        }
    }
}
