package com.familyshield.agent.update

import android.content.pm.PackageInstaller

/**
 * #1799: Per-pairing, per-ROM-fingerprint record that this device refused background
 * `PackageInstaller.Session.commit()` with a pre-prompt OEM refusal (e.g. MIUI
 * `PKMSImpl: assertCallerAndPackage: Permission denied` aborting in ~0.4 s).
 */
internal data class BackgroundInstallRefusal(
    val pairingKey: String,
    val fingerprint: String,
    val build: Long,
    val recordedAtMs: Long,
)

/**
 * #1799 (Claude Option A ruling 7671802066 + Codex review 7673055373): pure-JVM policy for Child
 * Full background-install refusal memory.
 *
 * Key invariants:
 * 1. Recorded ONLY on genuine pre-prompt OEM refusal (`confirmationShown == false`,
 *    `verificationRefused == false`, status `STATUS_FAILURE_ABORTED` or `STATUS_FAILURE_BLOCKED`).
 *    Never set on child `DECLINED`, post-prompt failures, Play Protect `REASON_VERIFICATION_REFUSED`,
 *    recoverable storage/generic/conflict/invalid/incompatible failures, download/network errors,
 *    or archive/manifest verification failures.
 * 2. Refusal memory NEVER skips `PackageInstaller.Session.commit()`: every eligible scheduled retry
 *    and every new build still probes background install (100% of existing manifest/APK verification
 *    checks unchanged).
 * 3. Preserves an active `FOREGROUND_VERIFICATION_REFUSED` state for the same build across later
 *    periodic refreshes so a routine reminder or Child Home card never replaces an explicit
 *    verification refusal.
 * 4. Cleared on successful background install (`Outcome.INSTALLED`), re-pair (`pairingKey` change),
 *    or OS/ROM update (`Build.FINGERPRINT` change).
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
     * Record persistent OEM refusal memory ONLY on genuine pre-prompt refusal (`ABORTED` or
     * `BLOCKED` before any confirmation prompt and not a Play Protect / package verifier refusal).
     * Post-prompt failures and recoverable generic/storage/device failures stay on the ordinary
     * retry path without creating persistent OEM refusal memory.
     */
    fun shouldRecordRefusal(
        status: Int,
        confirmationShown: Boolean,
        verificationRefused: Boolean,
    ): Boolean {
        if (confirmationShown || verificationRefused) return false
        return status == PackageInstaller.STATUS_FAILURE_ABORTED ||
            status == PackageInstaller.STATUS_FAILURE_BLOCKED
    }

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
     * Returns true when an explicit `FOREGROUND_VERIFICATION_REFUSED` state is already recorded
     * for [targetVersion] and must be preserved across later periodic refreshes (never replaced
     * with `FOREGROUND_RETRY`, an Update ready card, or a routine install reminder).
     */
    fun shouldPreserveVerificationRefused(
        currentForegroundVersion: Long?,
        currentForegroundAction: String?,
        targetVersion: Long,
    ): Boolean =
        targetVersion > 0L &&
            currentForegroundVersion == targetVersion &&
            currentForegroundAction == FullUpdateState.FOREGROUND_VERIFICATION_REFUSED

    /**
     * #1860 review (Codex 7674021515, Ahmed 7675284877): whether the install-result receiver may
     * clear the stored foreground handoff for this session. It must decide BEFORE clearing: a later
     * ordinary `SYSTEM_FAILURE` for the same build must never wipe an explicit
     * `FOREGROUND_VERIFICATION_REFUSED` handoff, or the preservation check that follows would see
     * nothing to preserve. `NEEDS_CONFIRMATION` keeps its handoff as before, and a fresh verifier
     * refusal clears and re-records its own state.
     */
    fun mayClearHandoffOnResult(
        outcome: FullUpdateResultPolicy.Outcome,
        reason: String?,
        currentForegroundVersion: Long?,
        currentForegroundAction: String?,
        targetVersion: Long,
    ): Boolean {
        if (outcome == FullUpdateResultPolicy.Outcome.NEEDS_CONFIRMATION) return false
        if (outcome == FullUpdateResultPolicy.Outcome.SYSTEM_FAILURE &&
            reason != FullUpdateResultPolicy.REASON_VERIFICATION_REFUSED &&
            shouldPreserveVerificationRefused(currentForegroundVersion, currentForegroundAction, targetVersion)
        ) {
            return false
        }
        return true
    }

    /**
     * Whether Child Home should show the persistent in-app "Update ready" card handing straight to
     * `FullUpdateInstallActivity` (or pending confirmation) using existing localized strings.
     * Never shows when [foregroundAction] is `FOREGROUND_VERIFICATION_REFUSED` for [pendingVersion].
     */
    fun shouldShowChildHomeUpdateCard(
        pendingVersion: Long,
        installedVersion: Long,
        retained: RetainedUpdateMetadata?,
        retainedFileExists: Boolean,
        foregroundVersion: Long?,
        foregroundAction: String?,
        hasActiveRefusal: Boolean,
    ): Boolean {
        if (pendingVersion <= installedVersion) return false
        if (shouldPreserveVerificationRefused(foregroundVersion, foregroundAction, pendingVersion)) {
            return false
        }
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
