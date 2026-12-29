package com.familyshield.agent.security

import android.content.Context
import android.os.SystemClock
import dagger.hilt.android.qualifiers.ApplicationContext
import java.util.concurrent.ConcurrentHashMap
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Three-way parent-PIN status.
 *
 * Taken ONCE per guard or UI decision so a temporary read failure between classification and the
 * PIN check lands in [UNVERIFIABLE], never in PIN setup or an action without a PIN.
 */
enum class ParentPinStatus {
    /** Encrypted store readable and parent-PIN hash is present and non-blank. */
    SET,

    /** Encrypted store readable, no hash, no non-secret PIN marker, and no sign that a PIN was lost. */
    CONFIRMED_ABSENT,

    /**
     * Store unreadable, runtime read failure, marker/evidence unreadable, or hash missing while
     * prior PIN marker or setup-completed evidence exists (P1 / P2). Guards stay armed; no PIN is
     * accepted; no attempts are counted; PIN setup and PIN-less action paths are closed.
     */
    UNVERIFIABLE,
    ;

    /** True when tamper guards must stay armed (`SET` and `UNVERIFIABLE`; false ONLY on `CONFIRMED_ABSENT`). */
    val guardsArmed: Boolean
        get() = this != CONFIRMED_ABSENT
}

/** Persists the salted parent-PIN hash in the encrypted store and answers 3-way status / verify queries. */
@Singleton
class ParentPinStore internal constructor(
    private val secureStore: SecureStore,
    private val markerStore: ParentPinMarkerStore,
    private val hasSetupCompleted: (deviceId: String?) -> Boolean,
    private val elapsedMsClock: () -> Long,
) {
    /**
     * Three-argument constructor preserved for trailing-lambda callers
     * (`ParentPinStore(secure, marker) { ... }`) across existing and independent test suites.
     */
    internal constructor(
        secureStore: SecureStore,
        markerStore: ParentPinMarkerStore,
        hasSetupCompleted: (deviceId: String?) -> Boolean,
    ) : this(
        secureStore = secureStore,
        markerStore = markerStore,
        hasSetupCompleted = hasSetupCompleted,
        elapsedMsClock = ::defaultElapsedMsClock,
    )

    @Inject
    constructor(
        @ApplicationContext context: Context,
        secureStore: SecureStore,
    ) : this(
        secureStore = secureStore,
        markerStore = SharedPrefsParentPinMarkerStore(context),
        hasSetupCompleted = { deviceId ->
            PriorProtectionEvidence.hasSetupCompletedEvidence(context, deviceId)
        },
    )

    /** Secondary constructor for pure JVM tests (backward compatible with existing unit tests). */
    internal constructor(secureStore: SecureStore) : this(
        secureStore = secureStore,
        markerStore = InMemoryParentPinMarkerStore(),
        hasSetupCompleted = { false },
    )

    /**
     * Per-identity monotonic cooldown for **failed** marker repair writes only.
     * Never caches PIN status, never defers a new identity's first repair, never affects [set],
     * and lives in memory only so a process restart always attempts the first repair immediately.
     */
    private val failedRepairAtMsByIdentity = ConcurrentHashMap<String, Long>()

    /**
     * Resolves the three-way parent-PIN status in a single encrypted-store read:
     * - Readable + non-blank hash -> backfills/repairs the non-secret marker if missing -> [ParentPinStatus.SET].
     * - Store unreadable / runtime read error -> [ParentPinStatus.UNVERIFIABLE].
     * - Readable + blank hash + (marker unreadable OR marker present) -> [ParentPinStatus.UNVERIFIABLE] (P2).
     * - Readable + blank hash + no marker + setupCompletedOnce + no pairing token -> [ParentPinStatus.UNVERIFIABLE] (P2).
     * - Readable + blank hash + no marker, otherwise -> [ParentPinStatus.CONFIRMED_ABSENT] (P3).
     */
    fun resolveStatus(
        deviceId: String? = null,
        setupCompletedOnce: Boolean? = null,
    ): ParentPinStatus {
        val stored = secureStore.getString(SecureStore.KEY_PARENT_PIN)
        if (secureStore.unreadable) return ParentPinStatus.UNVERIFIABLE
        if (!stored.isNullOrBlank()) {
            // Backfill / repair non-secret marker on first successful hash read,
            // applying N3 per-identity monotonic 60s cooldown ONLY after a failed repair commit.
            val marker = markerStore.readMarker()
            val trimmedId = deviceId?.trim()?.takeIf { it.isNotEmpty() }
            if (!marker.readable || !marker.present || (trimmedId != null && marker.deviceId != trimmedId)) {
                val targetId = trimmedId ?: marker.deviceId
                val identityKey = targetId.orEmpty()
                val nowElapsed = elapsedMsClock()
                val lastFailedAt = failedRepairAtMsByIdentity[identityKey]
                val cooledDown = lastFailedAt == null ||
                    nowElapsed < lastFailedAt ||
                    (nowElapsed - lastFailedAt) >= FAILED_MARKER_REPAIR_COOLDOWN_MS
                if (cooledDown) {
                    if (markerStore.markPinSetCommitted(targetId)) {
                        failedRepairAtMsByIdentity.remove(identityKey)
                    } else {
                        failedRepairAtMsByIdentity[identityKey] = nowElapsed
                    }
                }
            }
            return ParentPinStatus.SET
        }
        val marker = markerStore.readMarker()
        // [set] writes the hash and then the marker, so a marker that appeared after the read above means the PIN was
        // saved in between: read once more before calling it lost.
        if (marker.readable && marker.present && !secureStore.getString(SecureStore.KEY_PARENT_PIN).isNullOrBlank()) {
            return ParentPinStatus.SET
        }
        if (!marker.readable || marker.present) return ParentPinStatus.UNVERIFIABLE
        val completed = setupCompletedOnce ?: runCatching { hasSetupCompleted(deviceId) }.getOrDefault(true)
        if (completed && !pairingSecretsReadable()) return ParentPinStatus.UNVERIFIABLE
        return ParentPinStatus.CONFIRMED_ABSENT
    }

    /**
     * "Setup completed" says that every permission was granted once, not that a PIN was set: the parent may still be
     * on the PIN page. The PIN hash lives in the same encrypted store as the pairing token, so a readable token shows
     * that the store was not lost, and a missing hash without a PIN record then means that no PIN was ever set. A token
     * moved in from an older plain copy shows nothing of the kind.
     */
    private fun pairingSecretsReadable(): Boolean {
        val token = secureStore.getString(SecureStore.KEY_DEVICE_TOKEN)
        val movedIn = secureStore.getString(SecureStore.KEY_TOKEN_MOVED_IN)
        return !token.isNullOrBlank() && movedIn.isNullOrBlank() && !secureStore.unreadable
    }

    /** True ONLY when a parent PIN hash is verified readable and present ([ParentPinStatus.SET]). */
    fun isConfigured(): Boolean = resolveStatus() == ParentPinStatus.SET

    /** True when the encrypted store could be reopened non-destructively after being unreadable. */
    fun reopenIfUnreadable(): Boolean = secureStore.reopenIfUnreadable()

    /**
     * osra-security#24 / #792 (Antigravity B2): a new PIN starts with no wrong-try debt. Left behind, a
     * count of eight from the previous PIN would lock the *new* one for an hour on the first typo.
     *
     * writes the PIN hash synchronously via `.commit()` and
     * reads it back equal FIRST; ONLY then writes the non-secret marker via checked `.commit()`.
     * If the hash write or read-back fails, the marker is NOT written and this method returns `false`.
     * If the marker write fails after the hash is confirmed, the next successful hash read repairs it
     * immediately (not deferred by the N3 repair cooldown).
     */
    @Synchronized
    fun set(pin: String, deviceId: String? = null): Boolean {
        val hash = ParentPin.hash(pin)
        val committed = secureStore.putStringCommitted(SecureStore.KEY_PARENT_PIN, hash)
        if (!committed || secureStore.unreadable) return false
        val readBack = secureStore.getString(SecureStore.KEY_PARENT_PIN)
        if (secureStore.unreadable || readBack != hash) return false
        val trimmedId = deviceId?.trim()?.takeIf { it.isNotEmpty() }
        // Never defer set() or the first repair attempt after set().
        failedRepairAtMsByIdentity.remove(trimmedId.orEmpty())
        markerStore.markPinSetCommitted(trimmedId)
        clearAttempts(secureStore)
        return true
    }

    /**
     * The PIN from the page on the phone. That page can stay open for long, so the PIN is looked at again here, under the
     * same lock as [setPrehashed]: one that a parent has set in the meantime stays.
     */
    @Synchronized
    fun setFirst(pin: String, deviceId: String?, setupCompletedOnce: Boolean? = null): SetFirstResult =
        when (resolveStatus(deviceId, setupCompletedOnce)) {
            ParentPinStatus.SET -> SetFirstResult.ALREADY_SET
            ParentPinStatus.UNVERIFIABLE -> SetFirstResult.UNREADABLE
            ParentPinStatus.CONFIRMED_ABSENT -> if (set(pin, deviceId)) SetFirstResult.SAVED else SetFirstResult.WRITE_FAILED
        }

    enum class SetFirstResult { SAVED, ALREADY_SET, UNREADABLE, WRITE_FAILED }

    /**
     * #1108: store a PIN reset from the parent app, which arrives as the API-derived hash.
     *
     * - The value must be exactly the shape [ParentPin.hash] writes ([ParentPin.isPrehashed]), or nothing changes
     *   and the old PIN keeps working.
     * - The same [commandId] again (its ack was lost) is [SetPrehashedResult.ALREADY_APPLIED]: nothing is rewritten,
     *   so a PIN set on the phone since then survives the repeat.
     * - A command issued before the last one applied is [SetPrehashedResult.OUTDATED], so a late or replayed reset
     *   cannot bring an older PIN back.
     * - The wrong-try debt is cleared only once the new value is written to disk **and read back**; a write that did
     *   not land leaves the old PIN and its count as they were.
     * - A store that cannot be read takes nothing: its last reset is unknown, and what it writes is discarded.
     * - The non-secret PIN marker follows [set]: written only after the hash is confirmed, and a failed marker write is
     *   repaired by the next successful read.
     * - Nothing is stored once [stillPaired] is false: a removal ends the pairing first and then calls [clear].
     *
     * Synchronized because two pollers can hold the same command at once.
     */
    @Synchronized
    fun setPrehashed(
        pinHash: String?,
        commandId: String,
        issuedAtMs: Long,
        stillPaired: () -> Boolean = { true },
    ): SetPrehashedResult {
        if (pinHash == null || !ParentPin.isPrehashed(pinHash)) return SetPrehashedResult.INVALID_SHAPE
        if (!stillPaired()) return SetPrehashedResult.WRITE_FAILED
        val previous = PIN_AND_LAST_RESET.associateWith { secureStore.getString(it) }
        if (secureStore.unreadable) return SetPrehashedResult.WRITE_FAILED
        if (previous[SecureStore.KEY_PIN_RESET_ID] == commandId) return SetPrehashedResult.ALREADY_APPLIED
        val lastIssuedAtMs = previous[SecureStore.KEY_PIN_RESET_ISSUED_AT]?.toLongOrNull()
        if (lastIssuedAtMs != null && issuedAtMs <= lastIssuedAtMs) return SetPrehashedResult.OUTDATED

        val landed = secureStore.putStringsCommitted(
            mapOf(
                SecureStore.KEY_PARENT_PIN to pinHash,
                SecureStore.KEY_PIN_RESET_ID to commandId,
                SecureStore.KEY_PIN_RESET_ISSUED_AT to issuedAtMs.toString(),
            ),
        ) && secureStore.getString(SecureStore.KEY_PARENT_PIN) == pinHash && !secureStore.unreadable
        if (!landed) {
            // Put back what was there, so a half-applied change can never lock the parent out.
            secureStore.putStringsCommitted(previous)
            return SetPrehashedResult.WRITE_FAILED
        }
        val marker = markerStore.readMarker()
        if (!marker.readable || !marker.present) {
            failedRepairAtMsByIdentity.remove(marker.deviceId.orEmpty())
            markerStore.markPinSetCommitted(marker.deviceId)
        }
        clearAttempts(secureStore)
        return SetPrehashedResult.STORED
    }

    enum class SetPrehashedResult { STORED, ALREADY_APPLIED, OUTDATED, INVALID_SHAPE, WRITE_FAILED }

    /**
     * Constant-time check of [pin] against the stored hash. A PIN stored before #771 from an Arabic
     * keyboard still opens, and is re-hashed in its normalised form the first time it does.
     * Never accepts any PIN when the store is unreadable.
     */
    fun verify(pin: String): Boolean {
        val stored = secureStore.getString(SecureStore.KEY_PARENT_PIN)
        if (secureStore.unreadable || stored.isNullOrBlank()) return false
        val match = ParentPin.verifyMatch(pin, stored)
        if (match != ParentPin.Match.NONE) afterMatch(match, pin, stored)
        return match != ParentPin.Match.NONE
    }

    /** The comparison takes a moment: what was set or removed in between stays as it is. */
    @Synchronized
    private fun afterMatch(match: ParentPin.Match, pin: String, stored: String) {
        if (secureStore.getString(SecureStore.KEY_PARENT_PIN) == stored) {
            val marker = markerStore.readMarker()
            if (!marker.readable || !marker.present) {
                val identityKey = marker.deviceId.orEmpty()
                val nowElapsed = elapsedMsClock()
                val lastFailedAt = failedRepairAtMsByIdentity[identityKey]
                val cooledDown = lastFailedAt == null ||
                    nowElapsed < lastFailedAt ||
                    (nowElapsed - lastFailedAt) >= FAILED_MARKER_REPAIR_COOLDOWN_MS
                if (cooledDown) {
                    if (markerStore.markPinSetCommitted(marker.deviceId)) {
                        failedRepairAtMsByIdentity.remove(identityKey)
                    } else {
                        failedRepairAtMsByIdentity[identityKey] = nowElapsed
                    }
                }
            }
            ParentPin.upgradedStoredHashOnUse(match, pin)?.let { upgraded ->
                runCatching { secureStore.putString(SecureStore.KEY_PARENT_PIN, upgraded) }
            }
        }
    }

    /**
     * Clears the PIN (used only when the server authorises an unpair), its wrong-try debt, and the
     * non-secret PIN marker. False when the PIN or its marker may still be there.
     *
     * Only [com.familyshield.agent.network.DeviceUnlinker] may call this, after the server confirmed the removal.
     * A store that cannot be read is deleted: the marker goes first, because it is what protects the file. Otherwise
     * the old PIN could come back with the store and lock the next parent out.
     */
    @Synchronized
    fun clear(): Boolean {
        val markerGone = markerStore.clearCommitted()
        failedRepairAtMsByIdentity.clear()
        repeat(2) { // the store may turn unreadable during the write
            if (!secureStore.reopenAfterRemoval()) return false
            if (secureStore.unreadable) return markerGone
            if (secureStore.putStringsCommitted(PIN_AND_LAST_RESET.associateWith { null }) && !secureStore.unreadable) {
                clearAttempts(secureStore)
                return markerGone
            }
        }
        return false
    }

    /**
     * #792 (Antigravity B2): the keys [PinAttemptStore] owns, cleared here without taking a dependency on the
     * injected store — this class may be needed before Hilt is up (the gate opens from a service).
     */
    private fun clearAttempts(store: SecureStore) {
        store.putString(PinAttemptStore.KEY_FAILURES, null)
        store.putString(PinAttemptStore.KEY_LAST_FAILURE, null)
        store.putString(PinAttemptStore.KEY_LAST_FAILURE_ELAPSED, null)
        store.putString(PinAttemptStore.KEY_LAST_FAILURE_BOOT, null)
        store.putString(PinAttemptStore.KEY_ALERTED_AT, null)
    }

    companion object {
        /** #1108: the PIN and the note of the last reset change together, and go together. */
        private val PIN_AND_LAST_RESET =
            listOf(SecureStore.KEY_PARENT_PIN, SecureStore.KEY_PIN_RESET_ID, SecureStore.KEY_PIN_RESET_ISSUED_AT)

        /** Monotonic per-identity cooldown for failed marker repair writes (N3). */
        internal const val FAILED_MARKER_REPAIR_COOLDOWN_MS: Long = 60_000L

        private fun defaultElapsedMsClock(): Long =
            kotlin.runCatching { SystemClock.elapsedRealtime() }.getOrElse { System.nanoTime() / 1_000_000L }
    }
}
