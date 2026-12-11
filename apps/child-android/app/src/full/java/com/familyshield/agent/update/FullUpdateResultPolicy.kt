package com.familyshield.agent.update

import android.content.pm.PackageInstaller
import com.familyshield.agent.network.dto.AlertDto

/**
 * #1646: pure classification of [PackageInstaller] session results and one-alert-per-version
 * dedupe policy for Child Full over-the-air updates.
 *
 * Kept free of Android framework state so every status code and dedupe rule is JVM-tested.
 */
internal object FullUpdateResultPolicy {

    const val CATEGORY_UPDATE_DECLINED = "update_declined"
    const val REASON_ABORTED = "aborted"
    const val REASON_BLOCKED = "blocked"
    const val REASON_FAILURE = "failure"
    const val REASON_GUIDE_DISMISSED = "guide_dismissed"

    enum class Outcome {
        NEEDS_CONFIRMATION,
        INSTALLED,
        DECLINED,
        SYSTEM_FAILURE,
    }

    data class Classification(
        val outcome: Outcome,
        val reason: String? = null,
    )

    /**
     * Maps every [PackageInstaller] `EXTRA_STATUS` value to an [Outcome].
     *
     * User-caused refusals (`STATUS_FAILURE_ABORTED`, `STATUS_FAILURE_BLOCKED`, and generic
     * `STATUS_FAILURE` emitted by some OEM installers when confirmation is dismissed) alert the
     * parent at once. Purely non-user device/package failures (`CONFLICT`, `INCOMPATIBLE`,
     * `INVALID`, `STORAGE`) are logged without blaming the child.
     */
    fun classify(status: Int): Classification = when (status) {
        PackageInstaller.STATUS_PENDING_USER_ACTION -> Classification(Outcome.NEEDS_CONFIRMATION)
        PackageInstaller.STATUS_SUCCESS -> Classification(Outcome.INSTALLED)
        PackageInstaller.STATUS_FAILURE_ABORTED -> Classification(Outcome.DECLINED, REASON_ABORTED)
        PackageInstaller.STATUS_FAILURE_BLOCKED -> Classification(Outcome.DECLINED, REASON_BLOCKED)
        PackageInstaller.STATUS_FAILURE -> Classification(Outcome.DECLINED, REASON_FAILURE)
        PackageInstaller.STATUS_FAILURE_CONFLICT,
        PackageInstaller.STATUS_FAILURE_INCOMPATIBLE,
        PackageInstaller.STATUS_FAILURE_INVALID,
        PackageInstaller.STATUS_FAILURE_STORAGE,
        -> Classification(Outcome.SYSTEM_FAILURE)
        else -> Classification(Outcome.SYSTEM_FAILURE)
    }

    /** One-alert-per-version rule: never repeat the declined alert for the same [targetVersion]. */
    fun shouldAlertDeclined(targetVersion: Long, lastAlertedVersion: Long): Boolean =
        targetVersion > 0L && targetVersion != lastAlertedVersion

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
}
