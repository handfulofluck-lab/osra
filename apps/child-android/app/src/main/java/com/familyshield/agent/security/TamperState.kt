package com.familyshield.agent.security

import android.content.Context
import android.content.SharedPreferences
import android.os.SystemClock
import java.util.WeakHashMap

/**
 * Tiny persisted flag set by [GuardianAdminReceiver.onDisabled] and read by the tamper check, so a
 * device-admin removal survives the process death that often follows it and still reaches the parent
 * as an alert on the next poll. Not a secret (a boolean), so plain SharedPreferences is fine.
 */
object TamperState {
    private const val PREFS = "osra_tamper_state"
    private const val KEY_ADMIN_DISABLED_PENDING = "admin_disabled_pending"
    private const val KEY_ADMIN_DISABLED_AT_MS = "admin_disabled_at_ms"
    private const val KEY_ADMIN_DISABLED_DEVICE_ID = "admin_disabled_device_id"
    private const val KEY_ADMIN_DISABLED_PAIRING_TAG = "admin_disabled_pairing_tag"
    private const val KEY_ADMIN_ALERTS_POSTED = "admin_alerts_posted"
    private const val KEY_GRACE_UNTIL = "guard_grace_until_ms"

    /**
     * osra-security#29 review (Antigravity): when the accessibility service was last seen off. Both reporters — the
     * unbind alert and the 60-second poll — stamp their alert with this moment, so the server sees one dedupe key
     * for one switch-off instead of two pages.
     */
    private const val KEY_ACCESSIBILITY_DISABLED_AT = "accessibility_disabled_at_ms"
    private const val KEY_ACCESSIBILITY_REBOUND_AT = "accessibility_rebound_at_ms"
    private const val KEY_ACCESSIBILITY_OFF_REPORTED_AT = "accessibility_off_reported_at_ms"
    private const val KEY_PENDING_ACCESSIBILITY_OFF_WORK = "pending_accessibility_off_work"
    private const val KEY_OVERLAY_REVOKED_AT_MS = "overlay_revoked_at_ms"
    private const val KEY_PRIVATE_DNS_BYPASS_AT_MS = "private_dns_bypass_at_ms"
    private const val KEY_LAST_TIER = "last_tier"
    private const val KEY_SANCTIONED_UNTIL = "sanctioned_removal_until_ms"
    private const val KEY_SANCTIONED_PIN_VERIFIED = "sanctioned_removal_pin_verified"
    private const val KEY_ADMIN_REMOVED_BY_PARENT = "admin_removed_by_parent"
    private const val KEY_PROTECTION_REMOVED_PENDING_AT_MS = "protection_removed_pending_at_ms"
    private const val KEY_PROTECTION_REMOVED_PENDING_ENROLLMENT_KEY = "protection_removed_pending_enrollment_key"
    private const val KEY_PROTECTION_REMOVED_PENDING_DEVICE_ID = "protection_removed_pending_device_id"
    private const val KEY_PROTECTION_REMOVED_PENDING_EVENT_ID = "protection_removed_pending_event_id"
    private const val KEY_PROTECTION_REMOVED_PENDING_OBSERVED_INACTIVE = "protection_removed_pending_observed_inactive"
    private const val KEY_PROTECTION_REMOVED_PENDING_SUSPENDED = "protection_removed_pending_suspended"
    private const val KEY_PROTECTION_REMOVED_DELIVERED_ENROLLMENT_KEY = "protection_removed_delivered_enrollment_key"
    private const val KEY_PROTECTION_REMOVED_DELIVERED_EVENT_IDS = "protection_removed_delivered_event_ids"
    private const val KEY_PROTECTION_REMOVED_REJECTED_ENROLLMENT_KEY = "protection_removed_rejected_enrollment_key"
    private const val KEY_PROTECTION_REMOVED_REJECTED_EVENT_IDS = "protection_removed_rejected_event_ids"
    private const val KEY_PROTECTION_REMOVED_ACTIVE_ENROLLMENT_KEY = "protection_removed_active_enrollment_key"
    private const val KEY_PROTECTION_REMOVED_ACTIVE_ENROLLMENT_NONCE = "protection_removed_active_enrollment_nonce"
    private const val KEY_PROTECTION_REMOVED_SENT_AT_MS = "protection_removed_sent_at_ms"
    private const val KEY_GUARD_WINDOW_START_MS = "guard_window_start_ms"
    private const val KEY_GUARD_WINDOW_COUNT = "guard_window_count"
    private const val KEY_GUARD_WINDOW_SCREENS = "guard_window_screens"

    /** How many accepted dedupe keys are kept; a retry only ever needs the newest one. */
    private const val MAX_POSTED_KEYS = 4

    /** Bounded per-enrolment set size for delivered and rejected protection-removed event IDs (D1/D2/D3.1). */
    internal const val MAX_TRACKED_PROTECTION_REMOVED_EVENT_IDS = 16

    /** Serializes read/write/compare-and-clear on the protection-removed queue across threads. */
    private val PROTECTION_REMOVED_LOCK = Any()
    private val ACCESSIBILITY_RECOVERY_LOCK = Any()

    /** A finished alert and a new removal can meet: the time, the pairing and "still to be sent" change together. */
    private val ADMIN_REMOVED_LOCK = Any()

    /** Issue #1539: bounded in-process window while OSRA is waiting on its own runtime permission prompt. */
    internal const val OWN_PERMISSION_PROMPT_TIMEOUT_MS = 60_000L
    @Volatile private var ownPermissionPromptUntilMs = 0L

    /**
     * Issue #1539: marks an in-process "OSRA asked" window for PermissionController while an
     * OSRA-launched runtime permission prompt (comms, notifications, location, camera) is pending.
     * Cleared when the launcher result returns, on launch failure, or if the foreground switches
     * away from OSRA and PermissionController (so a child visit to App permissions still gates).
     */
    fun beginOwnPermissionPrompt() {
        ownPermissionPromptUntilMs = SystemClock.elapsedRealtime() + OWN_PERMISSION_PROMPT_TIMEOUT_MS
    }

    fun endOwnPermissionPrompt() {
        ownPermissionPromptUntilMs = 0L
    }

    fun hasPendingOwnPermissionPrompt(): Boolean =
        isOwnPermissionPromptActive(ownPermissionPromptUntilMs, SystemClock.elapsedRealtime())

    internal fun isOwnPermissionPromptActive(untilMs: Long, nowMs: Long): Boolean =
        untilMs > 0L && nowMs < untilMs

    fun isAdminDisabledPending(context: Context): Boolean =
        prefs(context).getBoolean(KEY_ADMIN_DISABLED_PENDING, false)

    /** Writes down a removed admin whose alert the parent still has to get. It replaces an earlier one. */
    internal fun noteAdminRemoved(context: Context, event: AdminRemovedEvent) =
        synchronized(ADMIN_REMOVED_LOCK) { writeAdminRemoved(context, event, pending = true) }

    /** The event that is written down, or else [event], which is then written down. Nothing becomes "still to be sent". */
    internal fun adminRemovedOr(context: Context, event: AdminRemovedEvent): AdminRemovedEvent =
        synchronized(ADMIN_REMOVED_LOCK) {
            readAdminRemoved(context) ?: event.also { writeAdminRemoved(context, it, isAdminDisabledPending(context)) }
        }

    /**
     * The event whose alert is still to be sent, as one reading. A record without a time comes from an earlier version:
     * it gets [nowMs] and no pairing, and [AlertPairing] has a rule for that.
     */
    internal fun pendingAdminRemoved(context: Context, nowMs: Long = System.currentTimeMillis()): AdminRemovedEvent? =
        synchronized(ADMIN_REMOVED_LOCK) {
            if (!isAdminDisabledPending(context)) return null
            adminRemovedOr(context, AdminRemovedEvent(nowMs, originDeviceId = null, originTag = null))
        }

    /** Nothing is left to do for the event of [atMs]. A newer one stays "still to be sent". */
    internal fun adminRemovedDone(context: Context, atMs: Long) = synchronized(ADMIN_REMOVED_LOCK) {
        if (atMs > 0L && prefs(context).getLong(KEY_ADMIN_DISABLED_AT_MS, 0L) == atMs) {
            prefs(context).edit().putBoolean(KEY_ADMIN_DISABLED_PENDING, false).apply()
        }
    }

    /** The admin is on again, so the next removal is a new event. */
    fun forgetAdminRemoved(context: Context) = synchronized(ADMIN_REMOVED_LOCK) {
        prefs(context).edit()
            .remove(KEY_ADMIN_DISABLED_PENDING)
            .remove(KEY_ADMIN_DISABLED_AT_MS)
            .remove(KEY_ADMIN_DISABLED_DEVICE_ID)
            .remove(KEY_ADMIN_DISABLED_PAIRING_TAG)
            .apply()
    }

    private fun readAdminRemoved(context: Context): AdminRemovedEvent? =
        prefs(context).getLong(KEY_ADMIN_DISABLED_AT_MS, 0L).takeIf { it > 0L }?.let {
            AdminRemovedEvent(
                atMs = it,
                originDeviceId = prefs(context).getString(KEY_ADMIN_DISABLED_DEVICE_ID, null),
                originTag = prefs(context).getString(KEY_ADMIN_DISABLED_PAIRING_TAG, null),
            )
        }

    private fun writeAdminRemoved(context: Context, event: AdminRemovedEvent, pending: Boolean) {
        prefs(context).edit()
            .putLong(KEY_ADMIN_DISABLED_AT_MS, event.atMs)
            .putString(KEY_ADMIN_DISABLED_DEVICE_ID, event.originDeviceId)
            .putString(KEY_ADMIN_DISABLED_PAIRING_TAG, event.originTag)
            .putBoolean(KEY_ADMIN_DISABLED_PENDING, pending)
            .apply()
    }

    /** True when the server already accepted an admin-removal alert with this dedupe key (#225). */
    fun isTamperAlertPosted(context: Context, key: String): Boolean =
        prefs(context).getStringSet(KEY_ADMIN_ALERTS_POSTED, emptySet()).orEmpty().contains(key)

    /** The most recent posted keys (bounded, unordered); absence does not prove an alert was never posted. */
    fun postedTamperAlertKeys(context: Context): Set<String> =
        prefs(context).getStringSet(KEY_ADMIN_ALERTS_POSTED, emptySet()).orEmpty().toSet()

    fun markTamperAlertPosted(context: Context, key: String) {
        val current = prefs(context).getStringSet(KEY_ADMIN_ALERTS_POSTED, emptySet()).orEmpty()
        val updated = (current + key).toList().takeLast(MAX_POSTED_KEYS).toSet()
        prefs(context).edit().putStringSet(KEY_ADMIN_ALERTS_POSTED, updated).apply()
    }

    /** Parent verified the PIN: the guard stands down until this wall-clock time (ADR-0010 §3). */
    fun grantGrace(context: Context, untilMs: Long) {
        prefs(context).edit().putLong(KEY_GRACE_UNTIL, untilMs).apply()
    }

    fun graceUntil(context: Context): Long = prefs(context).getLong(KEY_GRACE_UNTIL, 0L)

    /** Records when the service was last seen off; `0` means it is on (or was never off). */
    fun setAccessibilityDisabledAt(context: Context, atMs: Long) {
        prefs(context).edit().putLong(KEY_ACCESSIBILITY_DISABLED_AT, atMs).apply()
    }

    fun accessibilityDisabledAtMs(context: Context): Long =
        prefs(context).getLong(KEY_ACCESSIBILITY_DISABLED_AT, 0L)

    /**
     * #1726 follow-up (Fable): executes [block] under [ACCESSIBILITY_RECOVERY_LOCK] so the
     * `isRunning` transition in `AccessibilityMonitorService` and the post-send `isRunning` check +
     * `setAccessibilityOffReportedAt` write in `TamperAlertWorker` / `AccessibilityOffReceiver` are
     * mutually exclusive and can never strand a "back on" update.
     */
    fun <T> withAccessibilityRecoveryLock(block: () -> T): T =
        synchronized(ACCESSIBILITY_RECOVERY_LOCK) { block() }

    /**
     * #1706: records the off-episode instant once an `accessibility_off` / `accessibility` alert has
     * actually been POSTed, so rebinding sends at most one "back on" update for that off/on pair.
     */
    fun setAccessibilityOffReportedAt(context: Context, atMs: Long) {
        synchronized(ACCESSIBILITY_RECOVERY_LOCK) {
            prefs(context).edit().putLong(KEY_ACCESSIBILITY_OFF_REPORTED_AT, atMs).apply()
        }
    }

    fun accessibilityOffReportedAtMs(context: Context): Long =
        synchronized(ACCESSIBILITY_RECOVERY_LOCK) {
            prefs(context).getLong(KEY_ACCESSIBILITY_OFF_REPORTED_AT, 0L)
        }

    /** Atomically reads and clears the reported off-episode instant so concurrent rebinds emit at most once. */
    fun consumeAccessibilityOffReportedAt(context: Context): Long =
        synchronized(ACCESSIBILITY_RECOVERY_LOCK) {
            val p = prefs(context)
            val at = p.getLong(KEY_ACCESSIBILITY_OFF_REPORTED_AT, 0L)
            if (at > 0L) {
                p.edit().remove(KEY_ACCESSIBILITY_OFF_REPORTED_AT).apply()
            }
            at
        }

    /** #1706: records when the accessibility service last rebound so delayed workers compare against the grace window. */
    fun setAccessibilityReboundAt(context: Context, atMs: Long) {
        synchronized(ACCESSIBILITY_RECOVERY_LOCK) {
            prefs(context).edit().putLong(KEY_ACCESSIBILITY_REBOUND_AT, atMs).apply()
        }
    }

    fun accessibilityReboundAtMs(context: Context): Long =
        synchronized(ACCESSIBILITY_RECOVERY_LOCK) {
            prefs(context).getLong(KEY_ACCESSIBILITY_REBOUND_AT, 0L)
        }

    /** #1706: tracks the unique WorkManager name of a delayed brief-unbind check so rebinding inside grace cancels it. */
    fun setPendingAccessibilityOffWorkName(context: Context, workName: String) {
        synchronized(ACCESSIBILITY_RECOVERY_LOCK) {
            prefs(context).edit().putString(KEY_PENDING_ACCESSIBILITY_OFF_WORK, workName).apply()
        }
    }

    fun consumePendingAccessibilityOffWorkName(context: Context): String? =
        synchronized(ACCESSIBILITY_RECOVERY_LOCK) {
            val p = prefs(context)
            val name = p.getString(KEY_PENDING_ACCESSIBILITY_OFF_WORK, null)?.takeIf { it.isNotBlank() }
            if (name != null) {
                p.edit().remove(KEY_PENDING_ACCESSIBILITY_OFF_WORK).apply()
            }
            name
        }

    /** Clears the stored pending work name once that worker passes its grace re-check so retries are never cancelled. */
    fun clearPendingAccessibilityOffWorkNameIfMatches(context: Context, expectedWorkName: String) {
        synchronized(ACCESSIBILITY_RECOVERY_LOCK) {
            val p = prefs(context)
            val current = p.getString(KEY_PENDING_ACCESSIBILITY_OFF_WORK, null)
            if (current == expectedWorkName) {
                p.edit().remove(KEY_PENDING_ACCESSIBILITY_OFF_WORK).apply()
            }
        }
    }

    /** #1305 Item 30: pending overlay-revoked instant reused across lost-response retries; `0` when granted. */
    fun overlayRevokedAtMs(context: Context): Long =
        prefs(context).getLong(KEY_OVERLAY_REVOKED_AT_MS, 0L)

    fun setOverlayRevokedAt(context: Context, atMs: Long) {
        prefs(context).edit().putLong(KEY_OVERLAY_REVOKED_AT_MS, atMs).apply()
    }

    /** #1305 Item 30: pending Private DNS bypass instant reused across lost-response retries; `0` when cleared. */
    fun privateDnsBypassAtMs(context: Context): Long =
        prefs(context).getLong(KEY_PRIVATE_DNS_BYPASS_AT_MS, 0L)

    fun setPrivateDnsBypassAt(context: Context, atMs: Long) {
        prefs(context).edit().putLong(KEY_PRIVATE_DNS_BYPASS_AT_MS, atMs).apply()
    }

    /**
     * Marks a sanctioned admin removal window. [pinVerified] is true ONLY when the parent PIN was
     * verified on the guard screen (never on no-PIN setup or automated unlink).
     */
    fun markSanctionedRemoval(context: Context, untilMs: Long, pinVerified: Boolean = false) {
        prefs(context).edit()
            .putLong(KEY_SANCTIONED_UNTIL, untilMs)
            .putBoolean(KEY_SANCTIONED_PIN_VERIFIED, pinVerified)
            .apply()
    }

    /** The end of the parent-PIN removal window, or 0 when no removal was ever sanctioned. */
    fun sanctionedRemovalUntil(context: Context): Long =
        prefs(context).getLong(KEY_SANCTIONED_UNTIL, 0L)

    /** True only when the current sanctioned removal window was opened after parent-PIN verification. */
    fun isSanctionedRemovalPinVerified(context: Context): Boolean =
        prefs(context).getBoolean(KEY_SANCTIONED_PIN_VERIFIED, false)

    fun clearSanctionedRemovalPinVerified(context: Context) {
        prefs(context).edit().remove(KEY_SANCTIONED_PIN_VERIFIED).apply()
    }

    /**
     * True while this app's own parent-PIN removal has not been followed by a successful activation
     * (issue #188). The status screen uses it to explain an alert-only tier instead of claiming a
     * stuck Knox record; [GuardianAdminReceiver.onEnabled] and a protected `enrolmentOutcome()` clear it.
     */
    fun wasAdminRemovedByParent(context: Context): Boolean =
        prefs(context).getBoolean(KEY_ADMIN_REMOVED_BY_PARENT, false)

    fun setAdminRemovedByParent(context: Context, removed: Boolean) {
        prefs(context).edit().putBoolean(KEY_ADMIN_REMOVED_BY_PARENT, removed).apply()
    }

    /**
     * #1419: queued PIN-authorized protection removal bound
     * to the originating enrollment (`enrollmentKey` + `deviceId`) and a persisted 128-bit local
     * `eventId` alongside per-event `observedInactive` / `suspended` hold flags.
     */
    fun pendingProtectionRemoved(context: Context): PendingProtectionRemoved? =
        protectionRemovedStore(context).readPending()

    fun setPendingProtectionRemoved(context: Context, pending: PendingProtectionRemoved) {
        protectionRemovedStore(context).setPending(pending)
    }

    /** Clears any queued protection-removed notice so it cannot be dispatched or revived (e.g. `onEnabled`). */
    fun clearPendingProtectionRemoved(context: Context) {
        protectionRemovedStore(context).clearPending()
    }

    /**
     * Serialized compare-and-clear by event identity (`eventId` + `enrollmentKey` + `deviceId`,
     * ignoring hold flags). A newer replacement queued while an earlier dispatch was in flight is
     * preserved for its own worker.
     */
    fun clearPendingProtectionRemovedIfMatches(context: Context, expected: PendingProtectionRemoved): Boolean =
        protectionRemovedStore(context).clearPendingIfMatches(expected)

    /**
     * Matching-record transition persisting that Device Admin was observed inactive for [expected].
     * Never carries over to a replacement event and never lifts an existing suspension.
     */
    fun markPendingProtectionRemovedObservedInactiveIfMatches(
        context: Context,
        expected: PendingProtectionRemoved,
    ): Boolean = protectionRemovedStore(context).markObservedInactiveIfMatches(expected)

    /**
     * Reconciles a pending parent-removal notice when an unauthorized disable (`TAMPER_ALERT`)
     * arrives for [currentEnrollmentKey]:
     * - Unreadable / null / blank enrolment: suspends only the pending notice under lock without
     *   inferring a match, erasing it, or affecting any replacement.
     * - Known different enrolment: leaves pending notice untouched (dispatcher drops on mismatch).
     * - Confirmed same enrolment + `observedInactive == true`: supersedes (clears) the provably older notice.
     * - Confirmed same enrolment + `observedInactive == false`: keeps notice stored and marks `suspended = true`.
     * Never suppresses or alters the separate tamper alert path.
     */
    fun handleUnauthorizedAdminDisabled(
        context: Context,
        currentEnrollmentKey: String?,
    ): UnauthorizedDisablePendingAction =
        protectionRemovedStore(context).handleUnauthorizedAdminDisabled(currentEnrollmentKey)

    /** True iff [eventId] was already delivered for [enrollmentKey] (D1/D2; never compares wall clock). */
    fun isProtectionRemovedEventDelivered(
        context: Context,
        enrollmentKey: String,
        eventId: String,
    ): Boolean = protectionRemovedStore(context).isEventDelivered(enrollmentKey, eventId)

    /** True iff [eventId] was permanently rejected (4xx) for [enrollmentKey] (D3.1; separate from delivered). */
    fun isProtectionRemovedEventRejected(
        context: Context,
        enrollmentKey: String,
        eventId: String,
    ): Boolean = protectionRemovedStore(context).isEventRejected(enrollmentKey, eventId)

    /**
     * Serialized compare-and-update on delivery success (D1/D2/in-flight rules):
     * under [PROTECTION_REMOVED_LOCK], verifies [currentEnrollmentKey] still matches
     * [delivered.enrollmentKey], records [delivered.eventId] in the enrolment-scoped delivered set
     * (even if hold/suspended status changed in flight), and clears pending ONLY if it still
     * matches [delivered] by event identity. Writes nothing if enrolment changed while in flight.
     */
    fun recordProtectionRemovedSentIfMatches(
        context: Context,
        delivered: PendingProtectionRemoved,
        currentEnrollmentKey: String?,
    ): Boolean = protectionRemovedStore(context).recordSentAndClearIfMatches(delivered, currentEnrollmentKey)

    /**
     * Serialized compare-and-update on definitive permanent 4xx rejection (D3.1):
     * under [PROTECTION_REMOVED_LOCK], verifies [currentEnrollmentKey] still matches
     * [rejected.enrollmentKey], never undoes a previously recorded acknowledgement, records
     * [rejected.eventId] separately from delivered receipts, and retires pending ONLY if it still
     * matches [rejected] by event identity. Never touches `adminRemovedByParent`.
     */
    fun recordProtectionRemovedRejectedIfMatches(
        context: Context,
        rejected: PendingProtectionRemoved,
        currentEnrollmentKey: String?,
    ): Boolean = protectionRemovedStore(context).recordRejectedAndClearIfMatches(rejected, currentEnrollmentKey)

    /** Clears all enrollment-scoped protection-removed state on unpair / re-pair. */
    fun clearProtectionRemovedForRepair(context: Context) {
        protectionRemovedStore(context).clearForRepair()
    }

    /** Records the active enrolment key under [PROTECTION_REMOVED_LOCK] after `savePairing` commits. */
    fun setActiveProtectionRemovedEnrollmentKey(context: Context, enrollmentKey: String) {
        protectionRemovedStore(context).setActiveEnrollmentKey(enrollmentKey)
    }

    /** [setActiveProtectionRemovedEnrollmentKey] for a pairing that was interrupted; nothing otherwise. */
    fun finishActiveProtectionRemovedEnrollmentKey(context: Context, enrollmentKey: String) {
        protectionRemovedStore(context).finishActiveEnrollmentKey(enrollmentKey)
    }

    /**
     * Final atomic pre-send eligibility check under [PROTECTION_REMOVED_LOCK] (called from
     * `AgentSettings.confirmProtectionRemovedPreSend` while `transitionMutex` is held, preserving
     * `transitionMutex -> PROTECTION_REMOVED_LOCK` lock order).
     */
    fun confirmProtectionRemovedPreSend(
        context: Context,
        expected: PendingProtectionRemoved,
        freshPairingState: com.familyshield.agent.setup.PairingLifecycleState,
        freshDeviceId: String?,
        freshEnrollmentKey: String?,
        hasDurableEnrollmentKey: Boolean,
    ): PreSendGateDecision = protectionRemovedStore(context).confirmPreSendEligibility(
        expected = expected,
        freshPairingState = freshPairingState,
        freshDeviceId = freshDeviceId,
        freshEnrollmentKey = freshEnrollmentKey,
        hasDurableEnrollmentKey = hasDurableEnrollmentKey,
    )

    internal fun protectionRemovedStore(context: Context): SharedPrefsProtectionRemovedStore =
        SharedPrefsProtectionRemovedStore(prefs(context), PROTECTION_REMOVED_LOCK)

    /**
     * SharedPreferences-backed implementation of the single-lock enrolment-scoped protection-removed
     * store (exposed `internal` so JVM unit tests exercise the exact production persistence logic).
     */
    internal class SharedPrefsProtectionRemovedStore(
        private val prefs: SharedPreferences,
        private val lock: Any = Any(),
        private val maxTrackedEventIds: Int = MAX_TRACKED_PROTECTION_REMOVED_EVENT_IDS,
    ) {
        fun readPending(): PendingProtectionRemoved? = synchronized(lock) {
            readPendingLocked()
        }

        private fun readPendingLocked(): PendingProtectionRemoved? {
            val atMs = prefs.getLong(KEY_PROTECTION_REMOVED_PENDING_AT_MS, 0L)
            val enrollmentKey = prefs.getString(KEY_PROTECTION_REMOVED_PENDING_ENROLLMENT_KEY, null)?.trim()
            val deviceId = prefs.getString(KEY_PROTECTION_REMOVED_PENDING_DEVICE_ID, null)?.trim()
            if (atMs <= 0L || enrollmentKey.isNullOrEmpty() || deviceId.isNullOrEmpty()) return null
            var eventId = prefs.getString(KEY_PROTECTION_REMOVED_PENDING_EVENT_ID, null)?.trim()
            val observedInactive = prefs.getBoolean(KEY_PROTECTION_REMOVED_PENDING_OBSERVED_INACTIVE, false)
            val suspended = prefs.getBoolean(KEY_PROTECTION_REMOVED_PENDING_SUSPENDED, false)
            val unconfirmedId = getUnconfirmedMigratedId(prefs)
            if (eventId.isNullOrEmpty() || (unconfirmedId != null && eventId == unconfirmedId)) {
                // Safe upgrade migration for a pending notice stored before D1 event IDs existed: persist synchronously via checked commit() +
                // read-back. Android's SharedPreferencesImpl mutates its in-memory map before
                // waiting on disk flush AND skips disk writes when committing an equal value
                // (changesMade == false), so on retry after a failed commit we track the
                // unconfirmed value per SharedPreferences instance and always mint a fresh 128-bit
                // candidate until commit() + read-back durably succeeds.
                var candidate = ProtectionRemovedEventId.generate()
                if (candidate == eventId) {
                    candidate = ProtectionRemovedEventId.generate()
                }
                val committed = runCatching {
                    prefs.edit().putString(KEY_PROTECTION_REMOVED_PENDING_EVENT_ID, candidate).commit()
                }.getOrDefault(false)
                val readBack = if (committed) {
                    runCatching {
                        prefs.getString(KEY_PROTECTION_REMOVED_PENDING_EVENT_ID, null)?.trim()
                    }.getOrNull()
                } else {
                    null
                }
                if (!committed || readBack != candidate) {
                    setUnconfirmedMigratedId(prefs, candidate)
                    return PendingProtectionRemoved(
                        atMs = atMs,
                        enrollmentKey = enrollmentKey,
                        deviceId = deviceId,
                        eventId = "",
                        observedInactive = observedInactive,
                        suspended = suspended,
                        idPersisted = false,
                    )
                }
                clearUnconfirmedMigratedId(prefs)
                eventId = candidate
            }
            return PendingProtectionRemoved(
                atMs = atMs,
                enrollmentKey = enrollmentKey,
                deviceId = deviceId,
                eventId = eventId,
                observedInactive = observedInactive,
                suspended = suspended,
                idPersisted = true,
            )
        }

        fun setPending(pending: PendingProtectionRemoved) {
            synchronized(lock) {
                val enrollmentKey = pending.enrollmentKey.trim()
                val deviceId = pending.deviceId.trim()
                val eventId = pending.eventId.trim()
                if (pending.atMs <= 0L || enrollmentKey.isEmpty() || deviceId.isEmpty() || eventId.isEmpty() || eventId.contains('|')) {
                    clearPendingLocked()
                    return
                }
                clearUnconfirmedMigratedId(prefs)
                prefs.edit()
                    .putLong(KEY_PROTECTION_REMOVED_PENDING_AT_MS, pending.atMs)
                    .putString(KEY_PROTECTION_REMOVED_PENDING_ENROLLMENT_KEY, enrollmentKey)
                    .putString(KEY_PROTECTION_REMOVED_PENDING_DEVICE_ID, deviceId)
                    .putString(KEY_PROTECTION_REMOVED_PENDING_EVENT_ID, eventId)
                    .putBoolean(KEY_PROTECTION_REMOVED_PENDING_OBSERVED_INACTIVE, pending.observedInactive)
                    .putBoolean(KEY_PROTECTION_REMOVED_PENDING_SUSPENDED, pending.suspended)
                    .commit() // On the disk before its job is queued, because the job reads it from here.
            }
        }

        fun clearPending() {
            synchronized(lock) {
                clearPendingLocked()
            }
        }

        private fun clearPendingLocked() {
            clearUnconfirmedMigratedId(prefs)
            prefs.edit()
                .remove(KEY_PROTECTION_REMOVED_PENDING_AT_MS)
                .remove(KEY_PROTECTION_REMOVED_PENDING_ENROLLMENT_KEY)
                .remove(KEY_PROTECTION_REMOVED_PENDING_DEVICE_ID)
                .remove(KEY_PROTECTION_REMOVED_PENDING_EVENT_ID)
                .remove(KEY_PROTECTION_REMOVED_PENDING_OBSERVED_INACTIVE)
                .remove(KEY_PROTECTION_REMOVED_PENDING_SUSPENDED)
                .apply()
        }

        fun clearPendingIfMatches(expected: PendingProtectionRemoved): Boolean = synchronized(lock) {
            if (readPendingLocked()?.sameEventAs(expected) != true) return false
            clearPendingLocked()
            true
        }

        fun markObservedInactiveIfMatches(expected: PendingProtectionRemoved): Boolean = synchronized(lock) {
            val current = readPendingLocked() ?: return false
            if (!current.sameEventAs(expected)) return false
            if (!current.observedInactive) {
                prefs.edit()
                    .putBoolean(KEY_PROTECTION_REMOVED_PENDING_OBSERVED_INACTIVE, true)
                    .apply()
            }
            true
        }

        fun handleUnauthorizedAdminDisabled(currentEnrollmentKey: String?): UnauthorizedDisablePendingAction =
            synchronized(lock) {
                val current = readPendingLocked() ?: return UnauthorizedDisablePendingAction.NO_PENDING
                if (!current.canCompareEnrollment(currentEnrollmentKey)) {
                    // a failed/null/blank enrolment, or a
                    // device id standing in for the key on either side, suspends only the pending
                    // event under lock (never infers match, never erases).
                    prefs.edit()
                        .putBoolean(KEY_PROTECTION_REMOVED_PENDING_SUSPENDED, true)
                        .apply()
                    return UnauthorizedDisablePendingAction.SUSPENDED
                }
                if (current.enrollmentKey.trim() != currentEnrollmentKey?.trim()) {
                    return UnauthorizedDisablePendingAction.UNCHANGED_ENROLLMENT_UNKNOWN_OR_MISMATCH
                }
                if (current.observedInactive) {
                    clearPendingLocked()
                    UnauthorizedDisablePendingAction.SUPERSEDED
                } else {
                    prefs.edit()
                        .putBoolean(KEY_PROTECTION_REMOVED_PENDING_SUSPENDED, true)
                        .apply()
                    UnauthorizedDisablePendingAction.SUSPENDED
                }
            }

        fun isEventDelivered(enrollmentKey: String, eventId: String): Boolean = synchronized(lock) {
            val enrol = enrollmentKey.trim()
            val id = eventId.trim()
            if (enrol.isEmpty() || id.isEmpty()) return false
            val storedEnrol = prefs.getString(KEY_PROTECTION_REMOVED_DELIVERED_ENROLLMENT_KEY, null)?.trim()
            if (storedEnrol != enrol) return false
            decodeIdList(prefs.getString(KEY_PROTECTION_REMOVED_DELIVERED_EVENT_IDS, null)).contains(id)
        }

        fun isEventRejected(enrollmentKey: String, eventId: String): Boolean = synchronized(lock) {
            val enrol = enrollmentKey.trim()
            val id = eventId.trim()
            if (enrol.isEmpty() || id.isEmpty()) return false
            val storedEnrol = prefs.getString(KEY_PROTECTION_REMOVED_REJECTED_ENROLLMENT_KEY, null)?.trim()
            if (storedEnrol != enrol) return false
            decodeIdList(prefs.getString(KEY_PROTECTION_REMOVED_REJECTED_EVENT_IDS, null)).contains(id)
        }

        fun recordSentAndClearIfMatches(
            delivered: PendingProtectionRemoved,
            currentEnrollmentKey: String?,
        ): Boolean = synchronized(lock) {
            val enrol = delivered.enrollmentKey.trim()
            val id = delivered.eventId.trim()
            if (enrol.isEmpty() || id.isEmpty() || id.contains('|')) return false
            if (!isEnrollmentStillActiveLocked(enrol, currentEnrollmentKey)) return false

            val storedEnrol = prefs.getString(KEY_PROTECTION_REMOVED_DELIVERED_ENROLLMENT_KEY, null)?.trim()
            val ids = if (storedEnrol == enrol) {
                decodeIdList(prefs.getString(KEY_PROTECTION_REMOVED_DELIVERED_EVENT_IDS, null))
            } else {
                mutableListOf()
            }
            if (!ids.contains(id)) {
                ids.add(id)
            }
            val bounded = ids.takeLast(maxTrackedEventIds)
            val matched = readPendingLocked()?.sameEventAs(delivered) == true
            val editor = prefs.edit()
                .putString(KEY_PROTECTION_REMOVED_DELIVERED_ENROLLMENT_KEY, enrol)
                .putString(KEY_PROTECTION_REMOVED_DELIVERED_EVENT_IDS, bounded.joinToString("|"))
            if (matched) {
                removePendingKeys(editor)
            }
            editor.apply()
            matched
        }

        fun recordRejectedAndClearIfMatches(
            rejected: PendingProtectionRemoved,
            currentEnrollmentKey: String?,
        ): Boolean = synchronized(lock) {
            val enrol = rejected.enrollmentKey.trim()
            val id = rejected.eventId.trim()
            if (enrol.isEmpty() || id.isEmpty() || id.contains('|')) return false
            if (!isEnrollmentStillActiveLocked(enrol, currentEnrollmentKey)) return false

            val matched = readPendingLocked()?.sameEventAs(rejected) == true
            // D3.1: a late permanent rejection must NEVER undo or shadow a recorded acknowledgement.
            val deliveredEnrol = prefs.getString(KEY_PROTECTION_REMOVED_DELIVERED_ENROLLMENT_KEY, null)?.trim()
            val alreadyDelivered = deliveredEnrol == enrol &&
                decodeIdList(prefs.getString(KEY_PROTECTION_REMOVED_DELIVERED_EVENT_IDS, null)).contains(id)
            if (alreadyDelivered) {
                if (matched) {
                    clearPendingLocked()
                }
                return matched
            }

            val storedRejectedEnrol = prefs.getString(KEY_PROTECTION_REMOVED_REJECTED_ENROLLMENT_KEY, null)?.trim()
            val ids = if (storedRejectedEnrol == enrol) {
                decodeIdList(prefs.getString(KEY_PROTECTION_REMOVED_REJECTED_EVENT_IDS, null))
            } else {
                mutableListOf()
            }
            if (!ids.contains(id)) {
                ids.add(id)
            }
            val bounded = ids.takeLast(maxTrackedEventIds)
            val editor = prefs.edit()
                .putString(KEY_PROTECTION_REMOVED_REJECTED_ENROLLMENT_KEY, enrol)
                .putString(KEY_PROTECTION_REMOVED_REJECTED_EVENT_IDS, bounded.joinToString("|"))
            if (matched) {
                removePendingKeys(editor)
            }
            editor.apply()
            matched
        }

        fun clearForRepair() {
            synchronized(lock) {
                clearUnconfirmedMigratedId(prefs)
                clearUnconfirmedActiveMarker(prefs)
                val editor = prefs.edit()
                removePendingKeys(editor)
                editor
                    .remove(KEY_PROTECTION_REMOVED_DELIVERED_ENROLLMENT_KEY)
                    .remove(KEY_PROTECTION_REMOVED_DELIVERED_EVENT_IDS)
                    .remove(KEY_PROTECTION_REMOVED_REJECTED_ENROLLMENT_KEY)
                    .remove(KEY_PROTECTION_REMOVED_REJECTED_EVENT_IDS)
                    .remove(KEY_PROTECTION_REMOVED_SENT_AT_MS)
                    .remove(KEY_SANCTIONED_PIN_VERIFIED)
                    .remove(KEY_PROTECTION_REMOVED_ACTIVE_ENROLLMENT_NONCE)
                    // Empty sentinel blocks any in-flight late write or backfill from a prior enrolment under this lock.
                    .putString(KEY_PROTECTION_REMOVED_ACTIVE_ENROLLMENT_KEY, "")
                    .apply()
            }
        }

        fun setActiveEnrollmentKey(enrollmentKey: String) {
            synchronized(lock) {
                clearUnconfirmedActiveMarker(prefs)
                val trimmed = enrollmentKey.trim()
                prefs.edit()
                    .putString(KEY_PROTECTION_REMOVED_ACTIVE_ENROLLMENT_KEY, trimmed)
                    .apply()
            }
        }

        /**
         * [enrollmentKey] belongs to the pairing on disk. An empty mark, or that of an earlier pairing, means that the
         * pairing was interrupted before [setActiveEnrollmentKey]. No mark at all is an older version's:
         * [confirmPreSendEligibility] fills that one in.
         */
        fun finishActiveEnrollmentKey(enrollmentKey: String) {
            synchronized(lock) {
                val key = enrollmentKey.trim()
                val stored = prefs.getString(KEY_PROTECTION_REMOVED_ACTIVE_ENROLLMENT_KEY, null) ?: return
                if (key.isEmpty() || stored == key) return
                // What an earlier pairing left goes, a removal of this one that still waits stays.
                if (readPendingLocked()?.enrollmentKey != key) clearForRepair()
                setActiveEnrollmentKey(key)
            }
        }

        /**
         * Final atomic pre-send eligibility check under [lock] immediately before HTTP transport.
         *
         * Predicate:
         * 1. Current durable pending record must exist, have [PendingProtectionRemoved.idPersisted],
         *    match [expected] via `sameEventAs` (ignoring ordinary `observedInactive` flip), and NOT
         *    be suspended.
         * 2. Fresh pairing state must be `PAIRED` with matching non-blank `freshDeviceId` and
         *    `freshEnrollmentKey`.
         * 3. Active enrolment marker (`KEY_PROTECTION_REMOVED_ACTIVE_ENROLLMENT_KEY`):
         *    - `""` (explicit repair/clear sentinel) -> NEVER backfill -> `HOLD_RETRY`.
         *    - Non-null different key -> `HOLD_RETRY`.
         *    - Absent (`null`) or previously unconfirmed backfill:
         *      - Requires `hasDurableEnrollmentKey == true` (real DataStore `KEY_ENROLLMENT_KEY`,
         *        NEVER inferred from device ID alone). Otherwise `HOLD_RETRY` without discarding.
         *      - Backfills synchronously via checked `.commit()` + fresh nonce (defeating Android
         *        `SharedPreferencesImpl`'s `changesMade == false` short-circuit on retry) + read-back;
         *        on failure records unconfirmed marker and returns `HOLD_RETRY`.
         *    - Matching confirmed durable key -> `ALLOW_SEND`.
         */
        fun confirmPreSendEligibility(
            expected: PendingProtectionRemoved,
            freshPairingState: com.familyshield.agent.setup.PairingLifecycleState,
            freshDeviceId: String?,
            freshEnrollmentKey: String?,
            hasDurableEnrollmentKey: Boolean,
        ): PreSendGateDecision = synchronized(lock) {
            val current = readPendingLocked() ?: return PreSendGateDecision.STALE_OR_REPLACED
            if (!current.idPersisted) return PreSendGateDecision.HOLD_RETRY
            if (!current.sameEventAs(expected)) return PreSendGateDecision.STALE_OR_REPLACED
            if (current.suspended) return PreSendGateDecision.HOLD_SUSPENDED
            if (freshPairingState != com.familyshield.agent.setup.PairingLifecycleState.PAIRED) {
                return PreSendGateDecision.HOLD_RETRY
            }
            val expectedDev = expected.deviceId.trim()
            val expectedEnrol = expected.enrollmentKey.trim()
            val liveDev = freshDeviceId?.trim()
            val liveEnrol = freshEnrollmentKey?.trim()
            if (liveDev.isNullOrEmpty() || liveEnrol.isNullOrEmpty()) {
                return PreSendGateDecision.HOLD_RETRY
            }
            if (liveDev != expectedDev || liveEnrol != expectedEnrol) {
                return PreSendGateDecision.HOLD_RETRY
            }

            val storedActive = prefs.getString(KEY_PROTECTION_REMOVED_ACTIVE_ENROLLMENT_KEY, null)
            if (storedActive != null && storedActive.isEmpty()) {
                // Deliberate clearForRepair sentinel (""): never backfill.
                return PreSendGateDecision.HOLD_RETRY
            }
            if (storedActive != null && storedActive != expectedEnrol) {
                return PreSendGateDecision.HOLD_RETRY
            }

            val unconfirmedActive = getUnconfirmedActiveMarker(prefs)
            if (storedActive == null || (unconfirmedActive != null && storedActive == unconfirmedActive)) {
                // Missing active marker on an older in-place upgrade (or prior backfill commit failed).
                // Never infer continuity from deviceId alone: require verified durable KEY_ENROLLMENT_KEY.
                if (!hasDurableEnrollmentKey) {
                    return PreSendGateDecision.HOLD_RETRY
                }
                val nonce = ProtectionRemovedEventId.generate()
                val committed = runCatching {
                    prefs.edit()
                        .putString(KEY_PROTECTION_REMOVED_ACTIVE_ENROLLMENT_KEY, expectedEnrol)
                        .putString(KEY_PROTECTION_REMOVED_ACTIVE_ENROLLMENT_NONCE, nonce)
                        .commit()
                }.getOrDefault(false)
                val readBack = if (committed) {
                    runCatching {
                        prefs.getString(KEY_PROTECTION_REMOVED_ACTIVE_ENROLLMENT_KEY, null)
                    }.getOrNull()
                } else {
                    null
                }
                if (!committed || readBack != expectedEnrol) {
                    setUnconfirmedActiveMarker(prefs, expectedEnrol)
                    return PreSendGateDecision.HOLD_RETRY
                }
                clearUnconfirmedActiveMarker(prefs)
            }

            PreSendGateDecision.ALLOW_SEND
        }

        private fun isEnrollmentStillActiveLocked(targetEnrollmentKey: String, currentEnrollmentKey: String?): Boolean {
            val current = currentEnrollmentKey?.trim()
            if (current.isNullOrEmpty() || current != targetEnrollmentKey) return false
            val storedActive = prefs.getString(KEY_PROTECTION_REMOVED_ACTIVE_ENROLLMENT_KEY, null)
            return storedActive == null || storedActive == targetEnrollmentKey
        }

        private fun removePendingKeys(editor: SharedPreferences.Editor) {
            editor
                .remove(KEY_PROTECTION_REMOVED_PENDING_AT_MS)
                .remove(KEY_PROTECTION_REMOVED_PENDING_ENROLLMENT_KEY)
                .remove(KEY_PROTECTION_REMOVED_PENDING_DEVICE_ID)
                .remove(KEY_PROTECTION_REMOVED_PENDING_EVENT_ID)
                .remove(KEY_PROTECTION_REMOVED_PENDING_OBSERVED_INACTIVE)
                .remove(KEY_PROTECTION_REMOVED_PENDING_SUSPENDED)
        }

        private fun decodeIdList(raw: String?): MutableList<String> =
            raw?.split('|')?.map { it.trim() }?.filter { it.isNotEmpty() }?.toMutableList()
                ?: mutableListOf()

        companion object {
            private val unconfirmedMigratedEventIds = WeakHashMap<SharedPreferences, String>()
            private val unconfirmedActiveMarkers = WeakHashMap<SharedPreferences, String>()

            private fun getUnconfirmedMigratedId(prefs: SharedPreferences): String? =
                synchronized(unconfirmedMigratedEventIds) { unconfirmedMigratedEventIds[prefs] }

            private fun setUnconfirmedMigratedId(prefs: SharedPreferences, eventId: String) {
                synchronized(unconfirmedMigratedEventIds) { unconfirmedMigratedEventIds[prefs] = eventId }
            }

            private fun clearUnconfirmedMigratedId(prefs: SharedPreferences) {
                synchronized(unconfirmedMigratedEventIds) { unconfirmedMigratedEventIds.remove(prefs) }
            }

            private fun getUnconfirmedActiveMarker(prefs: SharedPreferences): String? =
                synchronized(unconfirmedActiveMarkers) { unconfirmedActiveMarkers[prefs] }

            private fun setUnconfirmedActiveMarker(prefs: SharedPreferences, enrollmentKey: String) {
                synchronized(unconfirmedActiveMarkers) { unconfirmedActiveMarkers[prefs] = enrollmentKey }
            }

            private fun clearUnconfirmedActiveMarker(prefs: SharedPreferences) {
                synchronized(unconfirmedActiveMarkers) { unconfirmedActiveMarkers.remove(prefs) }
            }
        }
    }

    /** Last protection tier observed by the agent, so a drop to NONE can be alerted exactly once. */
    fun lastTier(context: Context): String? = prefs(context).getString(KEY_LAST_TIER, null)

    fun setLastTier(context: Context, tier: String) {
        prefs(context).edit().putString(KEY_LAST_TIER, tier).apply()
    }

    /**
     * Issue #227: the current remove-protection attempt window, or null when none has opened. The
     * count is persisted before the alert POST so an offline failure cannot lose an attempt; the
     * window start survives process death, and neither value is derived from a screen the child can
     * dismiss.
     */
    fun guardAttemptWindow(context: Context): GuardAttemptWindow.State? {
        val p = prefs(context)
        val start = p.getLong(KEY_GUARD_WINDOW_START_MS, 0L)
        val count = p.getInt(KEY_GUARD_WINDOW_COUNT, 0)
        if (start <= 0L || count <= 0) return null
        val screens = GuardAttemptWindow.decodeScreens(p.getString(KEY_GUARD_WINDOW_SCREENS, null))
        return GuardAttemptWindow.State(windowStartMs = start, count = count, screens = screens)
    }

    fun setGuardAttemptWindow(context: Context, window: GuardAttemptWindow.State) {
        prefs(context).edit()
            .putLong(KEY_GUARD_WINDOW_START_MS, window.windowStartMs)
            .putInt(KEY_GUARD_WINDOW_COUNT, window.count)
            .putString(KEY_GUARD_WINDOW_SCREENS, GuardAttemptWindow.encodeScreens(window.screens))
            .apply()
    }

    /** A re-pair is a new device enrolment; its first guard attempt opens a fresh window. */
    fun clearGuardAttemptWindow(context: Context) {
        prefs(context).edit()
            .remove(KEY_GUARD_WINDOW_START_MS)
            .remove(KEY_GUARD_WINDOW_COUNT)
            .remove(KEY_GUARD_WINDOW_SCREENS)
            .apply()
    }

    private fun prefs(context: Context) =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
