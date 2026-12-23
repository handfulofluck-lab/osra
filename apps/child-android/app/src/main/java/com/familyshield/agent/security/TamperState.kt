package com.familyshield.agent.security

import android.content.Context
import android.os.SystemClock

/**
 * Tiny persisted flag set by [GuardianAdminReceiver.onDisabled] and read by the tamper check, so a
 * device-admin removal survives the process death that often follows it and still reaches the parent
 * as an alert on the next poll. Not a secret (a boolean), so plain SharedPreferences is fine.
 */
object TamperState {
    private const val PREFS = "osra_tamper_state"
    private const val KEY_ADMIN_DISABLED_PENDING = "admin_disabled_pending"
    private const val KEY_ADMIN_DISABLED_AT_MS = "admin_disabled_at_ms"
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
    private const val KEY_PROTECTION_REMOVED_SENT_AT_MS = "protection_removed_sent_at_ms"
    private const val KEY_GUARD_WINDOW_START_MS = "guard_window_start_ms"
    private const val KEY_GUARD_WINDOW_COUNT = "guard_window_count"
    private const val KEY_GUARD_WINDOW_SCREENS = "guard_window_screens"

    /** How many accepted dedupe keys are kept; a retry only ever needs the newest one. */
    private const val MAX_POSTED_KEYS = 4

    /** Serializes read/write/compare-and-clear on the protection-removed queue across threads. */
    private val PROTECTION_REMOVED_LOCK = Any()
    private val ACCESSIBILITY_RECOVERY_LOCK = Any()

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

    fun setAdminDisabledPending(context: Context, pending: Boolean) {
        prefs(context).edit().putBoolean(KEY_ADMIN_DISABLED_PENDING, pending).apply()
    }

    fun isAdminDisabledPending(context: Context): Boolean =
        prefs(context).getBoolean(KEY_ADMIN_DISABLED_PENDING, false)

    /**
     * Issue #225: the wall-clock time [GuardianAdminReceiver.onDisabled] observed the removal. It is
     * half of the alert's idempotency key, so every retry path (the expedited worker and the 60-s
     * drain) derives the same key for the same deactivation.
     */
    fun adminDisabledAtMs(context: Context): Long =
        prefs(context).getLong(KEY_ADMIN_DISABLED_AT_MS, 0L)

    fun setAdminDisabledAt(context: Context, atMs: Long) {
        prefs(context).edit().putLong(KEY_ADMIN_DISABLED_AT_MS, atMs).apply()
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
     * #1419: queued PIN-authorized protection removal bound to the originating enrollment
     * (`enrollmentKey` + `deviceId`). Returns null if cleared or missing enrollment identity.
     */
    fun pendingProtectionRemoved(context: Context): PendingProtectionRemoved? =
        synchronized(PROTECTION_REMOVED_LOCK) {
            readPendingProtectionRemovedLocked(context)
        }

    private fun readPendingProtectionRemovedLocked(context: Context): PendingProtectionRemoved? {
        val p = prefs(context)
        val atMs = p.getLong(KEY_PROTECTION_REMOVED_PENDING_AT_MS, 0L)
        val enrollmentKey = p.getString(KEY_PROTECTION_REMOVED_PENDING_ENROLLMENT_KEY, null)?.trim()
        val deviceId = p.getString(KEY_PROTECTION_REMOVED_PENDING_DEVICE_ID, null)?.trim()
        if (atMs <= 0L || enrollmentKey.isNullOrEmpty() || deviceId.isNullOrEmpty()) return null
        return PendingProtectionRemoved(
            atMs = atMs,
            enrollmentKey = enrollmentKey,
            deviceId = deviceId,
        )
    }

    fun setPendingProtectionRemoved(context: Context, pending: PendingProtectionRemoved) {
        synchronized(PROTECTION_REMOVED_LOCK) {
            val enrollmentKey = pending.enrollmentKey.trim()
            val deviceId = pending.deviceId.trim()
            if (pending.atMs <= 0L || enrollmentKey.isEmpty() || deviceId.isEmpty()) {
                clearPendingProtectionRemovedLocked(context)
                return
            }
            prefs(context).edit()
                .putLong(KEY_PROTECTION_REMOVED_PENDING_AT_MS, pending.atMs)
                .putString(KEY_PROTECTION_REMOVED_PENDING_ENROLLMENT_KEY, enrollmentKey)
                .putString(KEY_PROTECTION_REMOVED_PENDING_DEVICE_ID, deviceId)
                .apply()
        }
    }

    /** Clears any queued protection-removed notice so it cannot be dispatched or revived. */
    fun clearPendingProtectionRemoved(context: Context) {
        synchronized(PROTECTION_REMOVED_LOCK) {
            clearPendingProtectionRemovedLocked(context)
        }
    }

    private fun clearPendingProtectionRemovedLocked(context: Context) {
        prefs(context).edit()
            .remove(KEY_PROTECTION_REMOVED_PENDING_AT_MS)
            .remove(KEY_PROTECTION_REMOVED_PENDING_ENROLLMENT_KEY)
            .remove(KEY_PROTECTION_REMOVED_PENDING_DEVICE_ID)
            .apply()
    }

    /**
     * Serialized compare-and-clear: removes the queued pending record ONLY when it still equals
     * [expected] (exact `atMs`, `enrollmentKey`, `deviceId`). A newer replacement queued while an
     * earlier dispatch was in flight is preserved for its own worker.
     */
    fun clearPendingProtectionRemovedIfMatches(context: Context, expected: PendingProtectionRemoved): Boolean =
        synchronized(PROTECTION_REMOVED_LOCK) {
            if (readPendingProtectionRemovedLocked(context) != expected) return false
            clearPendingProtectionRemovedLocked(context)
            true
        }

    /**
     * Serialized compare-and-update on delivery success: advances `lastProtectionRemovedSentAtMs`
     * monotonically for [delivered] and clears the pending queue ONLY if it still matches
     * [delivered], preserving any newer replacement queued while the POST was in flight.
     */
    fun recordProtectionRemovedSentIfMatches(context: Context, delivered: PendingProtectionRemoved): Boolean =
        synchronized(PROTECTION_REMOVED_LOCK) {
            val p = prefs(context)
            val prevSent = p.getLong(KEY_PROTECTION_REMOVED_SENT_AT_MS, 0L)
            val nextSent = maxOf(prevSent, delivered.atMs)
            val current = readPendingProtectionRemovedLocked(context)
            val editor = p.edit().putLong(KEY_PROTECTION_REMOVED_SENT_AT_MS, nextSent)
            val matched = current == delivered
            if (matched) {
                editor
                    .remove(KEY_PROTECTION_REMOVED_PENDING_AT_MS)
                    .remove(KEY_PROTECTION_REMOVED_PENDING_ENROLLMENT_KEY)
                    .remove(KEY_PROTECTION_REMOVED_PENDING_DEVICE_ID)
            }
            editor.apply()
            matched
        }

    /** Clears all enrollment-scoped protection-removed state on unpair / re-pair. */
    fun clearProtectionRemovedForRepair(context: Context) {
        synchronized(PROTECTION_REMOVED_LOCK) {
            prefs(context).edit()
                .remove(KEY_PROTECTION_REMOVED_PENDING_AT_MS)
                .remove(KEY_PROTECTION_REMOVED_PENDING_ENROLLMENT_KEY)
                .remove(KEY_PROTECTION_REMOVED_PENDING_DEVICE_ID)
                .remove(KEY_PROTECTION_REMOVED_SENT_AT_MS)
                .remove(KEY_SANCTIONED_PIN_VERIFIED)
                .apply()
        }
    }

    /** #1419: last PIN-authorized removal instant successfully accepted by the server; guarantees once-only delivery. */
    fun lastProtectionRemovedSentAtMs(context: Context): Long =
        synchronized(PROTECTION_REMOVED_LOCK) {
            prefs(context).getLong(KEY_PROTECTION_REMOVED_SENT_AT_MS, 0L)
        }

    fun setLastProtectionRemovedSentAt(context: Context, atMs: Long) {
        synchronized(PROTECTION_REMOVED_LOCK) {
            prefs(context).edit().putLong(KEY_PROTECTION_REMOVED_SENT_AT_MS, atMs).apply()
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
