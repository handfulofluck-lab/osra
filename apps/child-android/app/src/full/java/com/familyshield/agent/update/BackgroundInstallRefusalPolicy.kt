package com.familyshield.agent.update

/**
 * #1799: Per-pairing, per-ROM-fingerprint record that this device refused background
 * `PackageInstaller.Session.commit()` with a pre-prompt `SYSTEM_FAILURE` (e.g. MIUI
 * `PKMSImpl: assertCallerAndPackage: Permission denied` aborting in ~0.4 s).
 */
internal data class BackgroundInstallRefusal(
    val pairingKey: String,
    val fingerprint: String,
    val build: Long,
    val recordedAtMs: Long,
)

/**
 * #1799 (Claude Option A ruling, 7671802066): pure-JVM policy for Child Full background-install
 * refusal memory.
 *
 * Key invariants:
 * 1. Recorded ONLY on pre-prompt `Outcome.SYSTEM_FAILURE` (never on child `DECLINED`, Play Protect
 *    `REASON_VERIFICATION_REFUSED`, download/network errors, or archive/manifest verification failures).
 * 2. Every NEW build (`targetVersion > activeRefusal.build`) STILL attempts background `commit`,
 *    because a 0.4 s pre-prompt abort is invisible to the child and is how we detect when MIUI,
 *    an OS update, or a setting starts allowing background self-updates again.
 * 3. For an already-refused build whose verified APK is already retained, repeated worker ticks do
 *    not spam `commit` or re-alert the parent; the tap-to-install notice and Child Home "Update
 *    ready" card stay available right away.
 * 4. Cleared on successful background install (`Outcome.INSTALLED`), re-pair (`pairingKey` change),
 *    or OS/ROM update (`Build.FINGERPRINT` change).
 * 5. Never skips or weakens any manifest or APK verification check.
 */
internal object BackgroundInstallRefusalPolicy {

    enum class ActiveState {
        NONE,
        ACTIVE,
        STALE_CLEAR,
    }

    data class Evaluation(
        val state: ActiveState,
        val active: BackgroundInstallRefusal? = null,
    )

    fun isWellFormed(record: BackgroundInstallRefusal?): Boolean =
        record != null &&
            record.pairingKey.isNotBlank() &&
            record.fingerprint.isNotBlank() &&
            !record.pairingKey.contains('\n') &&
            !record.pairingKey.contains('\r') &&
            !record.fingerprint.contains('\n') &&
            !record.fingerprint.contains('\r') &&
            record.build > 0L &&
            record.recordedAtMs > 0L

    /** Atomic single-value encoding so the 4-field record is persisted and read as one unit. */
    fun encode(record: BackgroundInstallRefusal): String? {
        val clean = record.copy(
            pairingKey = record.pairingKey.trim(),
            fingerprint = record.fingerprint.trim(),
        )
        if (!isWellFormed(clean)) return null
        return "${clean.pairingKey}\n${clean.fingerprint}\n${clean.build}\n${clean.recordedAtMs}"
    }

    fun decode(raw: String?): BackgroundInstallRefusal? {
        if (raw.isNullOrBlank()) return null
        val parts = raw.split('\n')
        if (parts.size != 4) return null
        val pairingKey = parts[0].trim()
        val fingerprint = parts[1].trim()
        val build = parts[2].trim().toLongOrNull() ?: return null
        val recordedAtMs = parts[3].trim().toLongOrNull() ?: return null
        val candidate = BackgroundInstallRefusal(
            pairingKey = pairingKey,
            fingerprint = fingerprint,
            build = build,
            recordedAtMs = recordedAtMs,
        )
        return if (isWellFormed(candidate)) candidate else null
    }

    /**
     * Record refusal memory ONLY on pre-prompt OS/OEM `SYSTEM_FAILURE` (never on child decline,
     * Play Protect / verifier refusal, installed success, or pending confirmation).
     */
    fun shouldRecordRefusal(classification: FullUpdateResultPolicy.Classification): Boolean =
        classification.outcome == FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE &&
            classification.reason != FullUpdateResultPolicy.REASON_VERIFICATION_REFUSED

    /**
     * Clear refusal memory on a successful background install (`Outcome.INSTALLED`).
     */
    fun shouldClearOnOutcome(classification: FullUpdateResultPolicy.Classification): Boolean =
        classification.outcome == FullUpdateResultPolicy.Outcome.INSTALLED

    /**
     * Evaluates a persisted refusal record against the active pairing and ROM fingerprint.
     * Any mismatch (re-pair, unpair, or OS/ROM update) returns [ActiveState.STALE_CLEAR] so the
     * caller deletes the stale record.
     */
    fun evaluate(
        stored: BackgroundInstallRefusal?,
        currentPairingKey: String?,
        currentFingerprint: String?,
    ): Evaluation {
        if (stored == null) return Evaluation(ActiveState.NONE, null)
        if (!isWellFormed(stored)) return Evaluation(ActiveState.STALE_CLEAR, null)
        val pairing = currentPairingKey?.trim().orEmpty()
        val fingerprint = currentFingerprint?.trim().orEmpty()
        if (pairing.isEmpty() || fingerprint.isEmpty()) {
            return Evaluation(ActiveState.STALE_CLEAR, null)
        }
        if (stored.pairingKey != pairing || stored.fingerprint != fingerprint) {
            return Evaluation(ActiveState.STALE_CLEAR, null)
        }
        return Evaluation(ActiveState.ACTIVE, stored)
    }

    /**
     * Whether `FullUpdateWorker` should call `PackageInstaller.Session.commit()` for [targetVersion]:
     * - Always `true` when no refusal is active.
     * - Always `true` for every NEW build (`targetVersion > activeRefusal.build`) — every build is a probe.
     * - Always `true` if no verified retained APK is on disk yet (fresh download + full verification + commit).
     * - `false` only when the exact same (or older) build was already refused on this pairing+fingerprint
     *   AND its verified APK is already retained on disk.
     */
    fun shouldAttemptBackgroundCommit(
        activeRefusal: BackgroundInstallRefusal?,
        targetVersion: Long,
        hasVerifiedRetained: Boolean,
    ): Boolean {
        if (targetVersion <= 0L) return false
        if (activeRefusal == null) return true
        if (targetVersion > activeRefusal.build) return true
        return !hasVerifiedRetained
    }

    /**
     * Whether Child Home should show the persistent in-app "Update ready" card handing straight to
     * `FullUpdateInstallActivity` (or pending confirmation) using existing localized strings.
     */
    fun shouldShowChildHomeUpdateCard(
        pendingVersion: Long,
        installedVersion: Long,
        retained: RetainedUpdateMetadata?,
        retainedFileExists: Boolean,
        foregroundAction: String?,
        hasActiveRefusal: Boolean,
    ): Boolean {
        if (pendingVersion <= installedVersion) return false
        if (foregroundAction == FullUpdateState.FOREGROUND_VERIFICATION_REFUSED) return false
        if (!RetainedUpdatePolicy.isWellFormed(retained) || !retainedFileExists) return false
        val activeRetained = requireNotNull(retained)
        if (activeRetained.versionCode <= installedVersion || activeRetained.versionCode < pendingVersion) {
            return false
        }
        return hasActiveRefusal ||
            foregroundAction == FullUpdateState.FOREGROUND_RETRY ||
            foregroundAction == FullUpdateState.FOREGROUND_CONFIRM
    }
}
