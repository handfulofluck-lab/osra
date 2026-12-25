package com.familyshield.agent.security

import com.familyshield.agent.network.dto.ProtectionRemovedDto
import com.familyshield.agent.setup.PairingLifecycleState
import java.io.IOException
import java.security.SecureRandom
import java.time.Instant
import kotlinx.coroutines.CancellationException
import retrofit2.HttpException

/**
 * Cryptographically random local event identifier for PIN-authorized protection-removal notices.
 *
 * - At least 128 random bits (16 bytes -> 32 lowercase hex chars) generated via [SecureRandom].
 * - Never derived from device ID, account, enrolment key, or wall clock.
 * - Local only (never included in the wire payload, never logged at INFO level, cleared with
 *   enrolment state on unpair / re-pair).
 */
object ProtectionRemovedEventId {
    const val RANDOM_BYTES: Int = 16
    const val HEX_LENGTH: Int = RANDOM_BYTES * 2

    private val secureRandom = SecureRandom()
    private val hexChars = "0123456789abcdef".toCharArray()

    fun generate(): String {
        val bytes = ByteArray(RANDOM_BYTES)
        secureRandom.nextBytes(bytes)
        val out = CharArray(HEX_LENGTH)
        for (i in 0 until RANDOM_BYTES) {
            val v = bytes[i].toInt() and 0xFF
            out[i * 2] = hexChars[v ushr 4]
            out[i * 2 + 1] = hexChars[v and 0x0F]
        }
        return String(out)
    }

    fun isValid(eventId: String?): Boolean = !eventId.isNullOrBlank()
}

/**
 * Queued PIN-authorized protection-removal notice bound to the exact enrolment that authorized it.
 *
 * Identity (D1):
 * - [eventId] is the sole event identity used for "same event", "already delivered", "already
 *   rejected", and "clear on match" (scoped to [enrollmentKey] + [deviceId]).
 * - [atMs] is display / wire-payload time only and is NEVER used for ordering or deduplication.
 * - [observedInactive] and [suspended] are per-event lifecycle hold flags that sit beside the
 *   event identity (persisted across restarts, never carried to a replacement event, and ignored
 *   by [sameEventAs] so an in-flight acknowledgement still records delivery and clears this event).
 */
data class PendingProtectionRemoved(
    val atMs: Long,
    val enrollmentKey: String,
    val deviceId: String,
    val eventId: String = ProtectionRemovedEventId.generate(),
    val observedInactive: Boolean = false,
    val suspended: Boolean = false,
    /**
     * False ONLY when a legacy pre-D1 pending notice could not durably persist its migrated
     * [eventId]. The dispatcher holds with [ProtectionRemovedDispatchOutcome.RETRY]
     * (0 HTTP, 0 erasure) instead of dispatching under an unpersisted transient ID.
     */
    val idPersisted: Boolean = true,
) {
    /**
     * True when the notice was queued without a durable enrolment key, so it carries the device id in
     * its place. The device id never proves the enrolment: such a notice is held,
     * never sent, never rebound to a later key and never superseded.
     */
    val isLegacyBound: Boolean
        get() = enrollmentKey.trim() == deviceId.trim()

    /** True only when both this notice and [currentEnrollmentKey] rest on a durable enrolment key. */
    fun canCompareEnrollment(currentEnrollmentKey: String?): Boolean {
        val current = currentEnrollmentKey?.trim()
        return !current.isNullOrEmpty() && current != deviceId.trim() && !isLegacyBound
    }

    /**
     * Event-identity comparison ignoring hold/lifecycle flags ([observedInactive], [suspended]).
     * Never matches an event with a blank [eventId] or different enrolment/device binding.
     */
    fun sameEventAs(other: PendingProtectionRemoved?): Boolean =
        other != null &&
            eventId.trim().isNotEmpty() &&
            eventId.trim() == other.eventId.trim() &&
            enrollmentKey.trim() == other.enrollmentKey.trim() &&
            deviceId.trim() == other.deviceId.trim()
}

/** Result of reading platform Device Admin active state during a worker/watchdog pass (D3.2 / A5). */
enum class AdminActiveReadState {
    ACTIVE,
    INACTIVE,
    UNKNOWN,
}

/** Result of reconciling a pending parent-removal notice when an unauthorized disable (`TAMPER_ALERT`) arrives. */
enum class UnauthorizedDisablePendingAction {
    /** No pending parent-removal notice was stored. */
    NO_PENDING,
    /** Current enrolment was readable and belonged to a different enrolment; pending notice untouched. */
    UNCHANGED_ENROLLMENT_UNKNOWN_OR_MISMATCH,
    /** Pending notice was provably older (confirmed same enrolment + [PendingProtectionRemoved.observedInactive] == true) and was cleared. */
    SUPERSEDED,
    /**
     * Pending notice was marked suspended (either confirmed same enrolment with ambiguous ordering,
     * or unreadable/null/blank current enrolment).
     */
    SUSPENDED,
}

/**
 * Pure policy and once-only dispatcher for `#1419` (`POST /v1/devices/:id/protection-removed`),
 * free of Android framework types so every security condition, enrolment-binding check, offline
 * retry, event-identity rule, and permanent-error path is tested deterministically on the JVM.
 */
object ProtectionRemovedPolicy {

    /** Exact literal accepted by `services/api/src/routes/devices.ts` (#1422). */
    const val REASON_PARENT_PIN: String = "parent_pin"

    /**
     * Three-way action for `GuardianAdminReceiver.onDisabled`:
     * - [DO_NOTHING]: not a sanctioned PIN-verified removal, or PIN is [ParentPinStatus.CONFIRMED_ABSENT].
     * - [ENQUEUE_AND_SEND_NOW]: sanctioned + `pinVerified` + [ParentPinStatus.SET].
     * - [ENQUEUE_FOR_RETRY_ONLY]: sanctioned + `pinVerified` + [ParentPinStatus.UNVERIFIABLE] — queue the
     *   enrolment-bound pending record for delayed delivery once the store recovers to `SET + S1`,
     *   with zero immediate HTTP attempt while status is unverifiable.
     */
    enum class OnDisabledAction {
        DO_NOTHING,
        ENQUEUE_AND_SEND_NOW,
        ENQUEUE_FOR_RETRY_ONLY,
    }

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

    /** Single-snapshot three-way decision for `GuardianAdminReceiver.onDisabled`. */
    fun onDisabledAction(
        outcome: AdminDisabledOutcome,
        pinStatus: ParentPinStatus,
        pinVerified: Boolean,
    ): OnDisabledAction {
        if (!outcome.notifiesServerProtectionRemoved || !pinVerified) {
            return OnDisabledAction.DO_NOTHING
        }
        return when (pinStatus) {
            ParentPinStatus.SET -> OnDisabledAction.ENQUEUE_AND_SEND_NOW
            ParentPinStatus.UNVERIFIABLE -> OnDisabledAction.ENQUEUE_FOR_RETRY_ONLY
            ParentPinStatus.CONFIRMED_ABSENT -> OnDisabledAction.DO_NOTHING
        }
    }

    /** Formats an epoch-millisecond instant as ISO-8601 UTC (`...Z`) matching Zod `z.string().datetime()`. */
    fun formatIsoUtc(atMs: Long): String = Instant.ofEpochMilli(atMs).toString()

    /**
     * Builds the exact `#1422` wire payload for a PIN-authorized removal at [atMs].
     * Local [PendingProtectionRemoved.eventId] is intentionally never added to the wire payload (D1).
     */
    fun buildPayload(atMs: Long): ProtectionRemovedDto = ProtectionRemovedDto(
        reason = REASON_PARENT_PIN,
        at = formatIsoUtc(atMs),
    )

    /**
     * Retry classification (#1419 7349485053)
     * (103 retryable / 97 permanent across 400..599):
     * - `408`, `428` (consent paused), `429`, `5xx` -> retry and keep pending (write nothing).
     * - Other 4xx (`400`, `401`, `403`, `404`, etc.) -> permanent rejection: retire only the matching
     *   pending event of the current enrolment, record rejection separately from successful delivery,
     *   and never clear the local `adminRemovedByParent` flag.
     */
    fun isRetryableHttpStatus(code: Int): Boolean =
        code == 408 || code == 428 || code == 429 || code >= 500
}

/**
 * Pure JVM-testable coordinator for `GuardianAdminReceiver.onDisabled` sanctioned parent removal: consumes the one-shot `pinVerified` flag once, resolves a single
 * [ParentPinStatus] snapshot, refuses to enqueue an unbound notice (blank `deviceId` or
 * `enrollmentKey`), mints a fresh 128-bit random local `eventId` (with `observedInactive = false`,
 * `suspended = false`), queues without sending on [ParentPinStatus.UNVERIFIABLE], and enqueues +
 * dispatches on [ParentPinStatus.SET].
 */
object GuardianAdminOnDisabledCoordinator {
    fun handleSanctionedRemoval(
        outcome: AdminDisabledOutcome,
        removedAtMs: Long,
        consumePinVerified: () -> Boolean,
        readDeviceId: () -> String?,
        readEnrollmentKey: () -> String?,
        resolvePinStatus: (deviceId: String?) -> ParentPinStatus,
        enqueue: (PendingProtectionRemoved) -> Unit,
        sendNow: () -> Unit,
        generateEventId: () -> String = ProtectionRemovedEventId::generate,
    ): ProtectionRemovedPolicy.OnDisabledAction {
        val pinVerified = consumePinVerified()
        val deviceId = readDeviceId()?.trim()
        val enrollmentKey = readEnrollmentKey()?.trim()
        val pinStatus = resolvePinStatus(deviceId)
        val action = ProtectionRemovedPolicy.onDisabledAction(outcome, pinStatus, pinVerified)
        if (action == ProtectionRemovedPolicy.OnDisabledAction.DO_NOTHING) {
            return action
        }
        if (removedAtMs <= 0L || deviceId.isNullOrEmpty() || enrollmentKey.isNullOrEmpty()) {
            // Never queue an unbound notice.
            return ProtectionRemovedPolicy.OnDisabledAction.DO_NOTHING
        }
        val eventId = generateEventId().trim()
        if (eventId.isEmpty()) {
            return ProtectionRemovedPolicy.OnDisabledAction.DO_NOTHING
        }
        enqueue(
            PendingProtectionRemoved(
                atMs = removedAtMs,
                enrollmentKey = enrollmentKey,
                deviceId = deviceId,
                eventId = eventId,
                observedInactive = false,
                suspended = false,
            ),
        )
        if (action == ProtectionRemovedPolicy.OnDisabledAction.ENQUEUE_AND_SEND_NOW) {
            sendNow()
        }
        return action
    }
}

/** Result of the final atomic pre-send eligibility gate immediately before HTTP transport. */
enum class PreSendGateDecision {
    /** Current durable record matches by event identity, is persisted and unsuspended, and active enrolment is verified. */
    ALLOW_SEND,
    /** Pending notice was suspended before transport started (e.g. intervening unauthorized disable). */
    HOLD_SUSPENDED,
    /** Pending notice was cleared or replaced by a different event before transport started. */
    STALE_OR_REPLACED,
    /** Pairing, enrolment/device binding, or durable active-enrolment marker is not currently confirmed; hold with RETRY. */
    HOLD_RETRY,
}

/** Result of one [ProtectionRemovedDispatcher.dispatch] execution. */
enum class ProtectionRemovedDispatchOutcome {
    /** Delivered to server and marked sent under the current enrolment (matching pending cleared). */
    SENT,
    /** No pending event, malformed pending, or this exact eventId was already delivered — 0 HTTP calls made. */
    ALREADY_DONE,
    /** Device is confirmed unpaired (`S0`) — matching pending cleared, 0 HTTP calls. */
    DROP_NOT_PAIRED,
    /** Queued event belongs to a different enrolment than the active pairing — matching pending cleared, 0 HTTP calls. */
    DROP_ENROLLMENT_MISMATCH,
    /** Parent PIN is confirmed absent (`CONFIRMED_ABSENT`) — matching pending cleared, 0 HTTP calls. */
    DROP_PIN_NOT_CONFIGURED,
    /** Confirmed re-enable (`observedInactive == true` followed by active admin) — matching pending cleared, 0 HTTP calls. */
    DROP_ADMIN_REENABLED,
    /** Transient network/server/consent/unverifiable-status/uncertain-identity failure — pending preserved for retry. */
    RETRY,
    /**
     * Worker/watchdog read admin active without prior [PendingProtectionRemoved.observedInactive] (D3.2):
     * ambiguous first-pass or active-only observation — pending stays open with backoff, 0 HTTP calls.
     */
    HOLD_ADMIN_ACTIVE_UNCONFIRMED,
    /**
     * Admin state reader threw an exception (D3.2 / A5): explicit unknown outcome — never read as active
     * or inactive, nothing erased, 0 HTTP calls, pending stays open with backoff.
     */
    HOLD_ADMIN_UNKNOWN,
    /**
     * Pending notice was suspended by an ambiguous second unauthorized disable:
     * no pass (including direct pass) delivers it; cleared only by confirmed re-enable, provably later
     * unauthorized disable, replacement, unpair, enrolment change, or `CONFIRMED_ABSENT`.
     */
    HOLD_SUSPENDED,
    /**
     * Pending notice carries the device id instead of a durable enrolment key
     * ([PendingProtectionRemoved.isLegacyBound]): kept as it is, 0 HTTP calls. Cleared only by confirmed
     * re-enable, replacement, unpair, a different device id, or `CONFIRMED_ABSENT`.
     */
    HOLD_LEGACY_BOUND,
    /**
     * Definitive permanent 4xx rejection (D3.1): retires only the matching pending eventId of the
     * current enrolment, recorded separately from successful delivery, preserving `adminRemovedByParent`.
     */
    PERMANENT_FAILURE,
    ;

    /** True when the pending event remains open/unresolved and should back off rather than finish. */
    val keepsPendingOpen: Boolean
        get() = this == RETRY ||
            this == HOLD_ADMIN_ACTIVE_UNCONFIRMED ||
            this == HOLD_ADMIN_UNKNOWN ||
            this == HOLD_SUSPENDED ||
            this == HOLD_LEGACY_BOUND
}

/**
 * Pure JVM reference in-memory store implementing the exact single-lock enrolment-scoped semantics
 * of [TamperState]'s protection-removed queue (D1, D2, D3.1, D3.2, supersession & suspension).
 */
class InMemoryProtectionRemovedStore(
    initialPending: PendingProtectionRemoved? = null,
    private val readCurrentEnrollmentKey: () -> String? = { initialPending?.enrollmentKey },
    private val maxTrackedEventIds: Int = DEFAULT_MAX_TRACKED_EVENT_IDS,
) {
    private val lock = Any()
    private var pendingValue: PendingProtectionRemoved? = initialPending
    private var deliveredEnrollmentKey: String? = null
    private val deliveredEventIds = ArrayDeque<String>()
    private var rejectedEnrollmentKey: String? = null
    private val rejectedEventIds = ArrayDeque<String>()

    val pending: PendingProtectionRemoved?
        get() = synchronized(lock) { pendingValue }

    fun readPending(): PendingProtectionRemoved? = synchronized(lock) { pendingValue }

    fun setPending(next: PendingProtectionRemoved?) = synchronized(lock) { pendingValue = next }

    fun clearPending() = synchronized(lock) { pendingValue = null }

    fun clearPendingIfMatches(expected: PendingProtectionRemoved): Boolean = synchronized(lock) {
        if (pendingValue?.sameEventAs(expected) != true) return false
        pendingValue = null
        true
    }

    fun markObservedInactiveIfMatches(expected: PendingProtectionRemoved): Boolean = synchronized(lock) {
        val current = pendingValue ?: return false
        if (!current.sameEventAs(expected)) return false
        if (!current.observedInactive) {
            pendingValue = current.copy(observedInactive = true)
        }
        true
    }

    fun handleUnauthorizedAdminDisabled(currentEnrollmentKey: String?): UnauthorizedDisablePendingAction =
        synchronized(lock) {
            val current = pendingValue ?: return UnauthorizedDisablePendingAction.NO_PENDING
            if (!current.canCompareEnrollment(currentEnrollmentKey)) {
                // on an unauthorized disable with failed/null/blank
                // current enrolment read, or a device id standing in for the key on either side,
                // suspend only the pending event under lock without inferring a match, erasing it,
                // or affecting any replacement.
                pendingValue = current.copy(suspended = true)
                return UnauthorizedDisablePendingAction.SUSPENDED
            }
            if (current.enrollmentKey.trim() != currentEnrollmentKey?.trim()) {
                // Known different enrolment stays untouched (dispatcher drops on mismatch).
                return UnauthorizedDisablePendingAction.UNCHANGED_ENROLLMENT_UNKNOWN_OR_MISMATCH
            }
            if (current.observedInactive) {
                pendingValue = null
                UnauthorizedDisablePendingAction.SUPERSEDED
            } else {
                pendingValue = current.copy(suspended = true)
                UnauthorizedDisablePendingAction.SUSPENDED
            }
        }

    fun isEventDelivered(enrollmentKey: String, eventId: String): Boolean = synchronized(lock) {
        val enrol = enrollmentKey.trim()
        val id = eventId.trim()
        enrol.isNotEmpty() && id.isNotEmpty() && deliveredEnrollmentKey == enrol && deliveredEventIds.contains(id)
    }

    fun isEventRejected(enrollmentKey: String, eventId: String): Boolean = synchronized(lock) {
        val enrol = enrollmentKey.trim()
        val id = eventId.trim()
        enrol.isNotEmpty() && id.isNotEmpty() && rejectedEnrollmentKey == enrol && rejectedEventIds.contains(id)
    }

    fun recordSentAndClearIfMatches(delivered: PendingProtectionRemoved): Boolean = synchronized(lock) {
        val enrol = delivered.enrollmentKey.trim()
        val id = delivered.eventId.trim()
        val activeEnrol = readCurrentEnrollmentKey()?.trim()
        if (enrol.isEmpty() || id.isEmpty() || activeEnrol != enrol) {
            return false
        }
        if (deliveredEnrollmentKey != enrol) {
            deliveredEnrollmentKey = enrol
            deliveredEventIds.clear()
        }
        if (!deliveredEventIds.contains(id)) {
            deliveredEventIds.addLast(id)
            while (deliveredEventIds.size > maxTrackedEventIds) {
                deliveredEventIds.removeFirst()
            }
        }
        val matched = pendingValue?.sameEventAs(delivered) == true
        if (matched) {
            pendingValue = null
        }
        matched
    }

    fun recordRejectedAndClearIfMatches(rejected: PendingProtectionRemoved): Boolean = synchronized(lock) {
        val enrol = rejected.enrollmentKey.trim()
        val id = rejected.eventId.trim()
        val activeEnrol = readCurrentEnrollmentKey()?.trim()
        if (enrol.isEmpty() || id.isEmpty() || activeEnrol != enrol) {
            return false
        }
        val matched = pendingValue?.sameEventAs(rejected) == true
        if (matched) {
            pendingValue = null
        }
        // D3.1: a late failure must never undo a recorded acknowledgement.
        if (deliveredEnrollmentKey == enrol && deliveredEventIds.contains(id)) {
            return matched
        }
        if (rejectedEnrollmentKey != enrol) {
            rejectedEnrollmentKey = enrol
            rejectedEventIds.clear()
        }
        if (!rejectedEventIds.contains(id)) {
            rejectedEventIds.addLast(id)
            while (rejectedEventIds.size > maxTrackedEventIds) {
                rejectedEventIds.removeFirst()
            }
        }
        matched
    }

    /**
     * Atomic pre-send eligibility check under [lock] immediately before HTTP transport. Checks current durable event identity (`sameEventAs`, ignoring
     * ordinary `observedInactive` updates), `idPersisted`, `!suspended`, fresh `PAIRED` state, and
     * matching live `(deviceId, enrollmentKey)` without mutating or discarding pending records.
     */
    fun confirmPreSendEligibility(
        expected: PendingProtectionRemoved,
        freshPairingState: PairingLifecycleState = PairingLifecycleState.PAIRED,
        freshDeviceId: String? = expected.deviceId,
        freshEnrollmentKey: String? = readCurrentEnrollmentKey(),
        hasDurableEnrollmentKey: Boolean = true,
    ): PreSendGateDecision = synchronized(lock) {
        val current = pendingValue ?: return PreSendGateDecision.STALE_OR_REPLACED
        if (!current.idPersisted) return PreSendGateDecision.HOLD_RETRY
        if (!current.sameEventAs(expected)) return PreSendGateDecision.STALE_OR_REPLACED
        if (current.suspended) return PreSendGateDecision.HOLD_SUSPENDED
        if (freshPairingState != PairingLifecycleState.PAIRED) return PreSendGateDecision.HOLD_RETRY
        val expectedDev = expected.deviceId.trim()
        val expectedEnrol = expected.enrollmentKey.trim()
        val liveDev = freshDeviceId?.trim()
        val liveEnrol = freshEnrollmentKey?.trim()
        val activeEnrol = readCurrentEnrollmentKey()?.trim()
        if (!hasDurableEnrollmentKey || liveDev.isNullOrEmpty() || liveEnrol.isNullOrEmpty()) {
            return PreSendGateDecision.HOLD_RETRY
        }
        if (liveDev != expectedDev || liveEnrol != expectedEnrol || activeEnrol != expectedEnrol) {
            return PreSendGateDecision.HOLD_RETRY
        }
        PreSendGateDecision.ALLOW_SEND
    }

    fun clearForRepair() = synchronized(lock) {
        pendingValue = null
        deliveredEnrollmentKey = null
        deliveredEventIds.clear()
        rejectedEnrollmentKey = null
        rejectedEventIds.clear()
    }

    companion object {
        const val DEFAULT_MAX_TRACKED_EVENT_IDS: Int = 16
    }
}

/**
 * Pure once-only sender shared by [ProtectionRemovedWorker] and JVM tests.
 *
 * Guarantees:
 * - Reads ONLY the persisted pending record (no revival fallback when cleared).
 * - Uses [PendingProtectionRemoved.eventId] scoped to [PendingProtectionRemoved.enrollmentKey]
 *   for delivery/rejection tracking and compare-and-clear — NEVER wall-clock `atMs` (D1/D2).
 * - Uses ONE [ParentPinStatus] snapshot and ONE [PairingLifecycleState] snapshot per dispatch pass.
 * - Drops ONLY on: invalid/blank pending, already delivered (`eventId`), confirmed re-enable
 *   (`observedInactive == true` then active admin), [ParentPinStatus.CONFIRMED_ABSENT], confirmed
 *   [PairingLifecycleState.UNPAIRED] (`S0`), readable mismatched `(deviceId, enrollmentKey)`, or
 *   definitive permanent 4xx (retiring only the matching `eventId` of the current enrolment).
 * - Holds pending open (0 HTTP, 0 erasure, linear 60s backoff, NO time/pass-count send or expiry)
 *   on: ambiguous active reading (`!observedInactive`), throwing/unknown admin read (`A5`),
 *   suspended notice (`HOLD_SUSPENDED`, including direct pass), a notice without a durable enrolment
 *   key (`HOLD_LEGACY_BOUND`, including direct pass), [ParentPinStatus.UNVERIFIABLE],
 *   uncertain/non-S1 pairing/identity, or retryable HTTP / I/O error.
 * - Direct pass (`fromOnDisabled = true`) intentionally skips `isAdminActive()` and NEVER stamps
 *   [PendingProtectionRemoved.observedInactive] (Q1): the `onDisabled`
 *   callback does not establish that an independent platform reader already observed inactive
 *   (AOSP removes the admin only after the callback finishes), so setting `observedInactive`
 *   prematurely would make the first transient active read look like a confirmed re-enablement.
 * - Known limit (D3.1): if a server acknowledgement is lost after the server accepted the event,
 *   a retry can deliver the same notice twice (preferable to silent loss).
 * - Never touches `adminRemovedByParent` on any outcome (including permanent 4xx).
 */
class ProtectionRemovedDispatcher(
    private val readPending: () -> PendingProtectionRemoved?,
    private val clearPendingIfMatches: (PendingProtectionRemoved) -> Boolean,
    private val isEventDelivered: (enrollmentKey: String, eventId: String) -> Boolean,
    private val isEventRejected: (enrollmentKey: String, eventId: String) -> Boolean = { _, _ -> false },
    private val recordSentAndClearIfMatches: suspend (PendingProtectionRemoved) -> Boolean,
    private val recordRejectedAndClearIfMatches: suspend (PendingProtectionRemoved) -> Boolean = { clearPendingIfMatches(it) },
    private val markObservedInactiveIfMatches: (PendingProtectionRemoved) -> Boolean = { false },
    private val isPaired: suspend () -> Boolean,
    private val readDeviceId: suspend () -> String?,
    private val readEnrollmentKey: suspend () -> String?,
    private val isPinConfigured: () -> Boolean = { true },
    private val isAdminActive: () -> Boolean,
    private val fromOnDisabled: Boolean = false,
    private val readPinStatus: (() -> ParentPinStatus)? = null,
    private val readPairingState: (suspend () -> PairingLifecycleState)? = null,
    private val confirmPreSend: suspend (PendingProtectionRemoved) -> PreSendGateDecision = { PreSendGateDecision.ALLOW_SEND },
) {
    suspend fun dispatch(
        post: suspend (deviceId: String, payload: ProtectionRemovedDto) -> Unit,
    ): ProtectionRemovedDispatchOutcome {
        val pending = readPending() ?: return ProtectionRemovedDispatchOutcome.ALREADY_DONE
        if (!pending.idPersisted) {
            // Legacy migration failed to persist a durable eventId:
            // never dispatch under a fresh transient ID and never erase the pending legacy notice.
            return ProtectionRemovedDispatchOutcome.RETRY
        }
        val pendingDeviceId = pending.deviceId.trim()
        val pendingEnrollmentKey = pending.enrollmentKey.trim()
        val pendingEventId = pending.eventId.trim()
        if (pending.atMs <= 0L || pendingDeviceId.isEmpty() || pendingEnrollmentKey.isEmpty() || pendingEventId.isEmpty()) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.ALREADY_DONE
        }
        if (isEventDelivered(pendingEnrollmentKey, pendingEventId)) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.ALREADY_DONE
        }
        if (isEventRejected(pendingEnrollmentKey, pendingEventId)) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.PERMANENT_FAILURE
        }

        val pinStatus = readPinStatus?.invoke()
            ?: if (isPinConfigured()) ParentPinStatus.SET else ParentPinStatus.CONFIRMED_ABSENT
        if (pinStatus == ParentPinStatus.CONFIRMED_ABSENT) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.DROP_PIN_NOT_CONFIGURED
        }

        val adminState: AdminActiveReadState? = if (fromOnDisabled) {
            null
        } else {
            try {
                if (isAdminActive()) AdminActiveReadState.ACTIVE else AdminActiveReadState.INACTIVE
            } catch (e: CancellationException) {
                throw e
            } catch (_: Throwable) {
                AdminActiveReadState.UNKNOWN
            }
        }

        if (adminState == AdminActiveReadState.ACTIVE && pending.observedInactive) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.DROP_ADMIN_REENABLED
        }
        if (adminState == AdminActiveReadState.INACTIVE && !pending.observedInactive) {
            markObservedInactiveIfMatches(pending)
        }

        val pairingState = readPairingState?.invoke()
        if (pairingState == PairingLifecycleState.UNPAIRED) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.DROP_NOT_PAIRED
        }
        if (pairingState == null && !isPaired()) {
            if (pinStatus == ParentPinStatus.UNVERIFIABLE) {
                return ProtectionRemovedDispatchOutcome.RETRY
            }
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.DROP_NOT_PAIRED
        }

        val currentDeviceId = runCatching { readDeviceId()?.trim() }.getOrNull()
        val currentEnrollmentKey = runCatching { readEnrollmentKey()?.trim() }.getOrNull()
        if (!currentDeviceId.isNullOrEmpty() && currentDeviceId != pendingDeviceId) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.DROP_ENROLLMENT_MISMATCH
        }
        if (!pending.isLegacyBound && !currentEnrollmentKey.isNullOrEmpty() && currentEnrollmentKey != pendingEnrollmentKey) {
            clearPendingIfMatches(pending)
            return ProtectionRemovedDispatchOutcome.DROP_ENROLLMENT_MISMATCH
        }

        // Hold paths (0 HTTP calls, pending preserved open; no time or pass-count send/expiry).
        if (pending.suspended) {
            return ProtectionRemovedDispatchOutcome.HOLD_SUSPENDED
        }
        if (pending.isLegacyBound) {
            return ProtectionRemovedDispatchOutcome.HOLD_LEGACY_BOUND
        }
        if (adminState == AdminActiveReadState.UNKNOWN) {
            return ProtectionRemovedDispatchOutcome.HOLD_ADMIN_UNKNOWN
        }
        if (adminState == AdminActiveReadState.ACTIVE) {
            return ProtectionRemovedDispatchOutcome.HOLD_ADMIN_ACTIVE_UNCONFIRMED
        }
        if (pinStatus == ParentPinStatus.UNVERIFIABLE) {
            return ProtectionRemovedDispatchOutcome.RETRY
        }
        if (pairingState != null && pairingState != PairingLifecycleState.PAIRED) {
            return ProtectionRemovedDispatchOutcome.RETRY
        }
        if (currentDeviceId.isNullOrEmpty() || currentEnrollmentKey.isNullOrEmpty()) {
            return if (pairingState != null) {
                ProtectionRemovedDispatchOutcome.RETRY
            } else {
                clearPendingIfMatches(pending)
                ProtectionRemovedDispatchOutcome.DROP_NOT_PAIRED
            }
        }
        if (!isPaired()) {
            return ProtectionRemovedDispatchOutcome.RETRY
        }

        // Final atomic pre-send eligibility gate immediately before HTTP transport. Both pairing and store locks are released
        // before returning here so no storage lock is ever held across HTTP.
        when (confirmPreSend(pending)) {
            PreSendGateDecision.ALLOW_SEND -> Unit
            PreSendGateDecision.HOLD_SUSPENDED -> return ProtectionRemovedDispatchOutcome.HOLD_SUSPENDED
            PreSendGateDecision.STALE_OR_REPLACED -> return ProtectionRemovedDispatchOutcome.ALREADY_DONE
            PreSendGateDecision.HOLD_RETRY -> return ProtectionRemovedDispatchOutcome.RETRY
        }

        return try {
            post(currentDeviceId, ProtectionRemovedPolicy.buildPayload(pending.atMs))
            recordSentAndClearIfMatches(pending)
            ProtectionRemovedDispatchOutcome.SENT
        } catch (e: HttpException) {
            if (ProtectionRemovedPolicy.isRetryableHttpStatus(e.code())) {
                ProtectionRemovedDispatchOutcome.RETRY
            } else {
                recordRejectedAndClearIfMatches(pending)
                ProtectionRemovedDispatchOutcome.PERMANENT_FAILURE
            }
        } catch (_: IOException) {
            ProtectionRemovedDispatchOutcome.RETRY
        }
    }
}
