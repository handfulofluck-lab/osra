package com.familyshield.agent.update

import android.content.pm.PackageInstaller
import com.familyshield.agent.network.dto.AlertDto
import java.security.MessageDigest

/**
 * #1646: pure classification of [PackageInstaller] session results and one-alert-per-version
 * dedupe policy for Child Full over-the-air updates.
 *
 * Kept free of Android framework state so every status code and dedupe rule is JVM-tested.
 */
internal object FullUpdateResultPolicy {

    const val CATEGORY_UPDATE_DECLINED = "update_declined"
    const val TYPE_UPDATE_BLOCKED = "update_blocked"
    const val REASON_ABORTED = "aborted"
    const val REASON_BLOCKED = "blocked"
    const val REASON_FAILURE = "failure"
    const val REASON_GUIDE_DISMISSED = "guide_dismissed"
    const val REASON_SYSTEM_BLOCKED = "system_blocked"

    enum class Outcome {
        NEEDS_CONFIRMATION,
        INSTALLED,
        DECLINED,
        SYSTEM_FAILURE,
    }

    const val REASON_VERIFICATION_REFUSED = "verification_refused"
    const val REASON_NOTIFICATIONS_BLOCKED = "notifications_blocked"

    // Only the explicit platform identifier is meaningful across OEMs. Never log raw status text.
    fun verifierRefused(statusMessage: String?): Boolean =
        statusMessage?.substringBefore(':')?.trim() == "INSTALL_FAILED_VERIFICATION_FAILURE"

    data class Classification(
        val outcome: Outcome,
        val reason: String? = null,
    )

    /**
     * Maps every [PackageInstaller] `EXTRA_STATUS` value to an [Outcome].
     *
     * User-caused refusals (`STATUS_FAILURE_ABORTED`, `STATUS_FAILURE_BLOCKED`) alert the parent
     * at once only when the app opened the system confirmation for this session. The pending-action
     * callback alone does not mean a notice or confirmation was shown.
     * Pre-prompt OS/OEM refusals (e.g. MIUI `PKMSImpl: assertCallerAndPackage: Permission denied`
     * emitting `INSTALL_FAILED_ABORTED` before any prompt), generic `STATUS_FAILURE`, and
     * device/package errors (`CONFLICT`, `INCOMPATIBLE`, `INVALID`, `STORAGE`) classify as
     * [Outcome.SYSTEM_FAILURE] so the child is never falsely accused; the 24 h old-version
     * backstop covers those devices honestly.
     */
    fun classify(
        status: Int,
        confirmationShown: Boolean = false,
        verificationRefused: Boolean = false,
    ): Classification {
        if (verificationRefused && status > PackageInstaller.STATUS_SUCCESS) {
            return Classification(Outcome.SYSTEM_FAILURE, REASON_VERIFICATION_REFUSED)
        }
        return when (status) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> Classification(Outcome.NEEDS_CONFIRMATION)
            PackageInstaller.STATUS_SUCCESS -> Classification(Outcome.INSTALLED)
            PackageInstaller.STATUS_FAILURE_ABORTED ->
                if (confirmationShown) Classification(Outcome.DECLINED, REASON_ABORTED)
                else Classification(Outcome.SYSTEM_FAILURE)
            PackageInstaller.STATUS_FAILURE_BLOCKED ->
                if (confirmationShown) Classification(Outcome.DECLINED, REASON_BLOCKED)
                else Classification(Outcome.SYSTEM_FAILURE)
            PackageInstaller.STATUS_FAILURE,
            PackageInstaller.STATUS_FAILURE_CONFLICT,
            PackageInstaller.STATUS_FAILURE_INCOMPATIBLE,
            PackageInstaller.STATUS_FAILURE_INVALID,
            PackageInstaller.STATUS_FAILURE_STORAGE,
            -> Classification(Outcome.SYSTEM_FAILURE)
            else -> Classification(Outcome.SYSTEM_FAILURE)
        }
    }

    /**
     * Returns true only when opening confirmation was recorded for this exact install session
     * and target build, so an earlier prompted session can never taint a subsequent
     * pre-prompt OEM refusal for the same build.
     */
    fun matchesPromptedSession(
        storedSessionId: Int,
        storedVersion: Long,
        sessionId: Int,
        targetVersion: Long,
    ): Boolean {
        if (storedVersion <= 0L || storedVersion != targetVersion) return false
        return if (sessionId >= 0 && storedSessionId >= 0) storedSessionId == sessionId else true
    }

    /**
     * One-alert-per-version rule: monotonically advance so repeats and delayed older callbacks
     * never re-alert.
     *
     * Ordering assumption (#1646 / ADR-0057): a lower [targetVersion] than [lastAlertedVersion]
     * can only arrive as a deferred callback from an earlier superseded install session, never as
     * a first-time lower-version offer. The shared anti-rollback checkpoint (`accepted_version`,
     * persisted durably in `full_update_state` by [FullUpdateState.accept] and enforced across
     * channels by [FullUpdatePolicy.verifyManifest]) refuses first-time lower manifests as
     * `STALE_MANIFEST` before any install session exists, and clearing app data resets both
     * `accepted_version` and `declined_alerted_version` together.
     */
    fun shouldAlertDeclined(targetVersion: Long, lastAlertedVersion: Long): Boolean =
        targetVersion > 0L && targetVersion > lastAlertedVersion.coerceAtLeast(0L)

    fun dedupeKey(deviceId: String?, targetVersion: Long): String? {
        if (deviceId.isNullOrBlank() || targetVersion <= 0L) return null
        return "$deviceId|$CATEGORY_UPDATE_DECLINED|$targetVersion"
    }

    /**
     * Builds the internal alert payload without raw Android status codes in user-facing text.
     * The server replaces English copy with canonical localized `bodyKey`/`bodyParams` on ingest.
     */
    fun buildDeclinedAlert(
        childId: String,
        deviceId: String?,
        targetVersion: Long,
        reason: String,
    ): AlertDto = AlertDto(
        childId = childId,
        deviceId = deviceId,
        severity = "warning",
        category = CATEGORY_UPDATE_DECLINED,
        title = "OSRA update not installed",
        body = "Your child didn't install the OSRA update. Their phone stays on the old version until it's installed.",
        metadata = buildMap {
            put("type", CATEGORY_UPDATE_DECLINED)
            if (targetVersion > 0L) put("targetBuild", targetVersion.toString())
            put("reason", reason)
        },
        dedupeKey = dedupeKey(deviceId, targetVersion),
    )

    /** The parent's text names the notification only when the child's phone can't show one. */
    fun blockedReason(noticeAvailable: Boolean): String =
        if (noticeAvailable) REASON_SYSTEM_BLOCKED else REASON_NOTIFICATIONS_BLOCKED

    /** #2647: how long an update may wait on the child's phone before the parent hears of it. */
    const val BLOCKED_ALERT_WAIT_MS = 60 * 60_000L

    /** Only where the child sees the notification and can tap it. With notifications off, or refused by Play Protect, at once. */
    fun blockedAlertWaitMs(reason: String): Long = if (reason == REASON_SYSTEM_BLOCKED) BLOCKED_ALERT_WAIT_MS else 0L

    /** After the hour: the build isn't in yet, and the parent hasn't heard that the child said no to it. */
    fun blockedAlertStillNeeded(reason: String, targetVersion: Long, installedVersion: Long, declinedAlertedVersion: Long): Boolean =
        targetVersion > installedVersion && (reason != REASON_SYSTEM_BLOCKED || declinedAlertedVersion < targetVersion)

    /** #1704: one blocked-auto-update parent alert per target build. */
    fun shouldAlertBlocked(targetVersion: Long, lastAlertedVersion: Long): Boolean =
        targetVersion > 0L && targetVersion != lastAlertedVersion

    /**
     * #1704 / osra-security#146: enrollment-scoped once-per-build claim for `update_blocked`.
     * Distinct from `update_declined`, and allows redelivery of the same build after re-pairing.
     */
    fun blockedClaimKey(enrollmentKey: String?, targetVersion: Long): String? {
        val key = enrollmentKey?.trim().orEmpty()
        if (key.isEmpty() || targetVersion <= 0L) return null
        return "$key|$targetVersion"
    }

    fun shouldClaimBlockedForEnrollment(
        enrollmentKey: String?,
        targetVersion: Long,
        previousClaimKey: String?,
    ): Boolean {
        val next = blockedClaimKey(enrollmentKey, targetVersion) ?: return false
        return next != previousClaimKey
    }

    /**
     * #1704 / osra-security#146: deterministic enrollment-scoped WorkManager unique name so
     * retries from an earlier enrollment cannot collide with or suppress a later enrollment.
     */
    fun blockedWorkName(enrollmentKey: String, targetVersion: Long): String {
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(enrollmentKey.trim().toByteArray(Charsets.UTF_8))
            .take(8)
            .joinToString("") { "%02x".format(it) }
        return "update_blocked_${digest}_$targetVersion"
    }

    /**
     * #1752: retry budget for [UpdateBlockedAlertWorker]. Keeping the local `(enrollment, build)`
     * claim once [MAX_BLOCKED_RETRY_ATTEMPTS] transient failures are exhausted is intentional:
     * the server's 24 h `outdatedFullUpdate` job shares `fullUpdateAttentionDedupeKey`
     * (`deviceId|update_overdue|build`) as the single-page backstop.
     */
    const val MAX_BLOCKED_RETRY_ATTEMPTS = 8

    fun shouldRetryBlockedAttempt(retryTransient: Boolean, runAttemptCount: Int): Boolean =
        retryTransient && runAttemptCount in 0 until MAX_BLOCKED_RETRY_ATTEMPTS

    /**
     * #1704 / osra-security#146 / #1752: verifies the queued alert still belongs to the active
     * enrollment (and has a valid paired child + device identity) before using current credentials
     * or attributing the alert to a child/device.
     */
    fun shouldSendBlockedForEnrollment(
        originEnrollmentKey: String?,
        currentEnrollmentKey: String?,
        currentChildId: String?,
        currentDeviceId: String? = null,
        requireDeviceId: Boolean = false,
    ): Boolean {
        val origin = originEnrollmentKey?.trim().orEmpty()
        val current = currentEnrollmentKey?.trim().orEmpty()
        val child = currentChildId?.trim().orEmpty()
        if (origin.isEmpty() || current != origin || child.isEmpty()) return false
        if (requireDeviceId && currentDeviceId?.trim().isNullOrEmpty()) return false
        return true
    }

    fun blockedDedupeKey(deviceId: String?, targetVersion: Long): String? {
        if (deviceId.isNullOrBlank() || targetVersion <= 0L) return null
        return "$deviceId|$TYPE_UPDATE_BLOCKED|$targetVersion"
    }

    /**
     * #1704: parent alert when the phone itself blocked background installation (e.g. MIUI
     * `PKMSImpl` pre-prompt `INSTALL_FAILED_ABORTED`). Distinct from `update_declined` so the
     * child is never blamed, carries zero raw Android status codes, and is canonicalized by the
     * server into `alertBodyUpdateBlocked` with the child's display name.
     */
    fun buildBlockedAlert(
        childId: String,
        deviceId: String?,
        targetVersion: Long,
        reason: String = REASON_SYSTEM_BLOCKED,
    ): AlertDto = AlertDto(
        childId = childId,
        deviceId = deviceId,
        severity = "warning",
        category = CATEGORY_UPDATE_DECLINED,
        title = "OSRA update needed on your child's phone",
        body = "The phone could not update OSRA by itself. Open OSRA on that phone and follow the update instructions.",
        metadata = buildMap {
            put("type", TYPE_UPDATE_BLOCKED)
            if (targetVersion > 0L) put("targetBuild", targetVersion.toString())
            put("reason", reason)
        },
        dedupeKey = blockedDedupeKey(deviceId, targetVersion),
    )
}

/** #1704: persisted proof metadata for an immutable retained Child Full update APK. */
internal data class RetainedUpdateMetadata(
    val versionCode: Long,
    val sha256: String,
    val size: Long,
)

/**
 * #1704 / osra-security#145: pure gating and lifetime policy for immutable target-and-digest
 * retained Child Full APK archives. Each verified archive lives under its own immutable filename
 * (`osra-update-<versionCode>-<sha256>.apk`) so a newer download never mutates bytes behind an
 * in-flight installer URI, stale notification taps preserve newer valid files, and cleanup stays
 * strictly scoped to builds at or below the completed version.
 */
internal object RetainedUpdatePolicy {
    private val sha256Hex = Regex("^[a-fA-F0-9]{64}$")
    private val archivePattern = Regex("^osra-update-([1-9]\\d*)-([a-fA-F0-9]{64})\\.apk$")
    // #1763 follow-up (Fable): Android's monotonic System.nanoTime() is non-negative, while JVM hosts
    // may produce negative origins; allow an optional leading '-' on the nanoTime suffix so both prune cleanly.
    private val stageTempPattern = Regex("^tmp-[1-9]\\d*--?\\d+\\.apk$")

    /** #1755: age floor before pruning an orphaned `tmp-*.apk` staging copy (spares any in-flight write). */
    const val ORPHANED_TMP_MAX_AGE_MS = 10L * 60L * 1000L

    enum class TapAction {
        /** Verify and hand off [TapResolution.archiveToVerify] directly to Android's system installer. */
        VERIFY_AND_INSTALL,
        /** Stale notification tapped while a newer build is already retained; preserve newer file and refresh notice. */
        REFRESH_NOTICE_FOR_NEWER,
        /** No valid retained archive available for this tap; request a fresh update check. */
        REQUEST_FRESH_CHECK,
    }

    data class TapResolution(
        val action: TapAction,
        val archiveToVerify: RetainedUpdateMetadata? = null,
        val clearObsoleteSlot: Boolean = false,
    )

    fun archiveFileName(versionCode: Long, sha256: String): String =
        "osra-update-$versionCode-${sha256.lowercase()}.apk"

    fun parseArchiveVersion(fileName: String): Long? =
        archivePattern.matchEntire(fileName)?.groupValues?.getOrNull(1)?.toLongOrNull()

    fun isWellFormed(metadata: RetainedUpdateMetadata?): Boolean =
        metadata != null &&
            metadata.versionCode > 0L &&
            metadata.size > 0L &&
            sha256Hex.matches(metadata.sha256)

    /** osra-security#145: single-value serialization so retained metadata is written and read atomically. */
    fun encodeMetadata(metadata: RetainedUpdateMetadata): String =
        "${metadata.versionCode}|${metadata.sha256.lowercase()}|${metadata.size}"

    fun decodeMetadata(raw: String?): RetainedUpdateMetadata? {
        val parts = raw?.trim()?.split('|') ?: return null
        if (parts.size != 3) return null
        val version = parts[0].toLongOrNull() ?: return null
        val sha256 = parts[1].trim().lowercase()
        val size = parts[2].toLongOrNull() ?: return null
        val candidate = RetainedUpdateMetadata(versionCode = version, sha256 = sha256, size = size)
        return if (isWellFormed(candidate)) candidate else null
    }

    /**
     * #1752 (note a): returns true only when a corrupt file at [candidate]'s destination path is
     * unreferenced (not the currently active published retained archive) and may safely be unlinked
     * before atomically renaming a freshly verified APK into place.
     */
    fun canReplaceUnreferencedCorruptDestination(
        activeRetained: RetainedUpdateMetadata?,
        candidate: RetainedUpdateMetadata,
    ): Boolean {
        if (!isWellFormed(candidate)) return false
        if (activeRetained == null) return true
        return archiveFileName(activeRetained.versionCode, activeRetained.sha256) !=
            archiveFileName(candidate.versionCode, candidate.sha256)
    }

    /** Atomic publish gate: never regress a newer retained build back to an older one. */
    fun shouldPublishRetained(
        current: RetainedUpdateMetadata?,
        candidate: RetainedUpdateMetadata,
    ): Boolean {
        if (!isWellFormed(candidate)) return false
        if (current != null && candidate.versionCode < current.versionCode) return false
        return true
    }

    fun resolveForTap(
        current: RetainedUpdateMetadata?,
        expectedTargetVersion: Long,
        installedVersion: Long,
    ): TapResolution {
        if (!isWellFormed(current)) {
            return TapResolution(TapAction.REQUEST_FRESH_CHECK, clearObsoleteSlot = current != null)
        }
        val active = requireNotNull(current)
        if (active.versionCode <= installedVersion) {
            return TapResolution(TapAction.REQUEST_FRESH_CHECK, clearObsoleteSlot = true)
        }
        if (expectedTargetVersion > 0L && active.versionCode > expectedTargetVersion) {
            // Stale notification tap while a newer build is already retained: preserve the newer archive.
            return TapResolution(
                action = TapAction.REFRESH_NOTICE_FOR_NEWER,
                archiveToVerify = active,
                clearObsoleteSlot = false,
            )
        }
        if (expectedTargetVersion > 0L && active.versionCode < expectedTargetVersion) {
            // Current slot holds an older build than requested; do not delete it, fetch fresh instead.
            return TapResolution(TapAction.REQUEST_FRESH_CHECK, clearObsoleteSlot = false)
        }
        return TapResolution(
            action = TapAction.VERIFY_AND_INSTALL,
            archiveToVerify = active,
            clearObsoleteSlot = false,
        )
    }

    fun canInstallRetained(
        metadata: RetainedUpdateMetadata?,
        installedVersion: Long,
        expectedTargetVersion: Long,
        fileExists: Boolean,
        fileSize: Long,
    ): Boolean {
        if (!isWellFormed(metadata) || !fileExists) return false
        val active = requireNotNull(metadata)
        if (active.versionCode <= installedVersion) return false
        if (expectedTargetVersion > 0L && active.versionCode != expectedTargetVersion) return false
        return fileSize == active.size
    }

    fun shouldDeleteRetained(
        metadata: RetainedUpdateMetadata?,
        installedVersion: Long,
    ): Boolean = metadata != null && installedVersion >= metadata.versionCode

    /** Scoped metadata cleanup: only clear the slot when its build is at or below [upToVersion]. */
    fun shouldClearMetadataOnCleanup(
        current: RetainedUpdateMetadata?,
        upToVersion: Long,
    ): Boolean = current != null && upToVersion > 0L && current.versionCode <= upToVersion

    /** Scoped verification-failure cleanup: only clear the slot if it still names the exact failed archive. */
    fun shouldClearMetadataOnVerifyFailure(
        current: RetainedUpdateMetadata?,
        failed: RetainedUpdateMetadata,
    ): Boolean = current != null &&
        current.versionCode == failed.versionCode &&
        current.sha256.equals(failed.sha256, ignoreCase = true)

    /**
     * Scoped file cleanup: deletes legacy mutable `pending.apk`, temp files, and immutable archives
     * for builds `<= upToVersion`, while preserving any immutable archive for a newer build
     * (`> upToVersion`) or the active retained identity when it is newer than [upToVersion].
     */
    fun shouldDeleteArchiveOnCleanup(
        fileName: String,
        upToVersion: Long,
        activeIdentity: RetainedUpdateMetadata?,
    ): Boolean {
        if (activeIdentity != null &&
            activeIdentity.versionCode > upToVersion &&
            fileName == archiveFileName(activeIdentity.versionCode, activeIdentity.sha256)
        ) {
            return false
        }
        if (fileName == "pending.apk" || fileName == "pending.apk.tmp") return true
        val parsedVersion = parseArchiveVersion(fileName) ?: return false
        return upToVersion > 0L && parsedVersion <= upToVersion
    }

    /**
     * #1755: returns true when [fileName] is a staging temp leftover (`tmp-<version>-<nanos>.apk`)
     * older than [ORPHANED_TMP_MAX_AGE_MS], sparing any in-flight copy and any immutable archive.
     */
    fun shouldPruneOrphanedTempFile(
        fileName: String,
        lastModifiedMs: Long,
        nowMs: Long,
    ): Boolean {
        if (!stageTempPattern.matches(fileName)) return false
        if (lastModifiedMs <= 0L || nowMs < lastModifiedMs) return false
        return nowMs - lastModifiedMs >= ORPHANED_TMP_MAX_AGE_MS
    }

    /** Picks the target version to advertise on a notice without regressing behind an already-retained newer build. */
    fun effectiveNoticeTargetVersion(
        callbackTargetVersion: Long,
        currentRetained: RetainedUpdateMetadata?,
    ): Long {
        val activeVersion = currentRetained?.versionCode ?: 0L
        return maxOf(callbackTargetVersion, activeVersion)
    }
}
