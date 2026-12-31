package com.familyshield.agent.update

import android.content.Context
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.di.WorkerEntryPoint
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout

/**
 * #1646: delivers the immediate `update_declined` parent alert when a Full update confirmation is
 * declined, blocked by Play Protect, cancelled, or dismissed.
 *
 * Follows the same direct-POST-first pattern as `UninstallAlertNotifier` + `SosRetryWorker`:
 * posts directly on `Dispatchers.IO` with a bounded timeout, and falls back to an **unconstrained**
 * WorkManager retry if offline so a VPN-bound JobScheduler constraint cannot stall delivery.
 * Enforces the one-alert-per-version rule locally via [FullUpdateState] and server-side via `dedupeKey`.
 */
internal object UpdateDeclinedNotifier {
    private const val DIRECT_TIMEOUT_MS = 4_000L
    private const val TAG = "UpdateDeclinedNotifier"
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    fun reportDeclined(context: Context, targetVersion: Long, reason: String) {
        val appContext = context.applicationContext
        val state = FullUpdateState(appContext)
        val effectiveVersion = if (targetVersion > 0L) targetVersion else state.pendingVersion()
        if (!state.claimDeclinedAlert(effectiveVersion)) return

        scope.launch {
            val posted = postNow(appContext, effectiveVersion, reason)
            if (!posted) {
                // Keep the version claimed in local state? Release only if we enqueue a retry so
                // duplicate UI taps don't double-enqueue while the retry handles delivery.
                UpdateDeclinedAlertWorker.enqueue(appContext, effectiveVersion, reason)
            }
        }
    }

    internal suspend fun postNow(appContext: Context, targetVersion: Long, reason: String): Boolean =
        runCatching {
            withTimeout(DIRECT_TIMEOUT_MS) {
                val entry = EntryPointAccessors.fromApplication(appContext, WorkerEntryPoint::class.java)
                val settings = entry.agentSettings()
                val childId = settings.childId() ?: return@withTimeout true
                val deviceId = settings.deviceId()
                entry.apiService().postInternalAlert(
                    FullUpdateResultPolicy.buildDeclinedAlert(
                        childId = childId,
                        deviceId = deviceId,
                        targetVersion = targetVersion,
                        reason = reason,
                    ),
                )
                Log.i(TAG, "update_declined alert posted for build=$targetVersion")
                true
            }
        }.onFailure { err ->
            Log.w(TAG, "direct update_declined alert failed; queueing retry", err)
        }.getOrDefault(false)
}

/** Unconstrained WorkManager fallback retry for [UpdateDeclinedNotifier] (see `#1521` rationale). */
class UpdateDeclinedAlertWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        val targetVersion = inputData.getLong(KEY_TARGET_VERSION, 0L)
        if (targetVersion <= 0L) return Result.success()
        val reason = inputData.getString(KEY_REASON) ?: FullUpdateResultPolicy.REASON_ABORTED
        val posted = UpdateDeclinedNotifier.postNow(applicationContext, targetVersion, reason)
        return if (posted || runAttemptCount >= MAX_ATTEMPTS) Result.success() else Result.retry()
    }

    companion object {
        private const val KEY_TARGET_VERSION = "target_version"
        private const val KEY_REASON = "reason"
        private const val MAX_ATTEMPTS = 8

        fun enqueue(context: Context, targetVersion: Long, reason: String) {
            if (targetVersion <= 0L) return
            val request = OneTimeWorkRequestBuilder<UpdateDeclinedAlertWorker>()
                .setInputData(
                    workDataOf(
                        KEY_TARGET_VERSION to targetVersion,
                        KEY_REASON to reason,
                    ),
                )
                .setBackoffCriteria(BackoffPolicy.LINEAR, 30L, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(
                "update_declined_$targetVersion",
                ExistingWorkPolicy.KEEP,
                request,
            )
        }
    }
}

/**
 * #1704 / osra-security#146: immutable enrollment snapshot read from settings right before sending
 * a queued `update_blocked` alert so an alert captured under one enrollment can never be attributed
 * to a replacement enrollment after unpair/re-pair.
 */
internal data class BlockedAlertEnrollment(
    val enrollmentKey: String?,
    val childId: String?,
    val deviceId: String?,
)

internal enum class BlockedAlertSendOutcome {
    SENT,
    DISCARDED_STALE_ENROLLMENT,
    RETRY_TRANSIENT,
}

/**
 * #1704: delivers the `update_blocked` parent alert, after an hour if the child can still tap (#2647), when background Child Full
 * installation fails for a system/OEM reason (e.g. MIUI `PKMSImpl: Permission denied` before any
 * confirmation prompt). Uses the same direct-POST-first + unconstrained WorkManager retry pattern,
 * binds every initial send and retry to the originating immutable enrollment key (`osra-security#146`),
 * and enforces the one-alert-per-version rule per enrollment locally via [FullUpdateState] and
 * server-side via the shared attention `dedupeKey`.
 */
internal object UpdateBlockedNotifier {
    private const val DIRECT_TIMEOUT_MS = 4_000L
    private const val TAG = "UpdateBlockedNotifier"
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    fun reportBlocked(context: Context, targetVersion: Long, reason: String) {
        val appContext = context.applicationContext
        val entry = runCatching {
            EntryPointAccessors.fromApplication(appContext, WorkerEntryPoint::class.java)
        }.getOrNull() ?: return
        val originEnrollmentKey = entry.agentSettings().enrollmentKeySync()?.takeIf { it.isNotBlank() } ?: return
        val state = FullUpdateState(appContext)
        val effectiveVersion = if (targetVersion > 0L) targetVersion else state.pendingVersion()
        val waitMs = FullUpdateResultPolicy.blockedAlertWaitMs(reason)
        if (state.claimBlockedAlert(originEnrollmentKey, effectiveVersion)) {
            if (waitMs > 0L) {
                state.startBlockedAlertWait(originEnrollmentKey, effectiveVersion)
                UpdateBlockedAlertWorker.enqueue(appContext, originEnrollmentKey, effectiveVersion, reason, waitMs)
                return
            }
        } else {
            // #2647: a planned alert goes out now when the child can no longer do it alone.
            if (waitMs > 0L || !state.endBlockedAlertWait(originEnrollmentKey, effectiveVersion)) return
            UpdateBlockedAlertWorker.cancel(appContext, originEnrollmentKey, effectiveVersion)
        }

        scope.launch {
            when (postForEnrollment(appContext, originEnrollmentKey, effectiveVersion, reason)) {
                BlockedAlertSendOutcome.SENT -> Unit
                BlockedAlertSendOutcome.DISCARDED_STALE_ENROLLMENT ->
                    UpdateBlockedAlertWorker.cancel(appContext, originEnrollmentKey, effectiveVersion)
                BlockedAlertSendOutcome.RETRY_TRANSIENT ->
                    UpdateBlockedAlertWorker.enqueue(appContext, originEnrollmentKey, effectiveVersion, reason)
            }
        }
    }

    /**
     * Pure JVM-testable delivery engine (`osra-security#146` + `#1752` note c + `#1755`):
     * verifies that [originEnrollmentKey] still matches the active enrollment and carries a valid
     * paired `(childId, deviceId)` identity immediately before invoking transport. This narrows
     * the client-side window; on the wire, the server independently authenticates the device HMAC
     * signature on `/v1/alerts/internal` and rejects a cross-device mismatch (400).
     */
    internal suspend fun deliverForEnrollment(
        originEnrollmentKey: String,
        targetVersion: Long,
        readCurrentEnrollment: suspend () -> BlockedAlertEnrollment?,
        postAlert: suspend (com.familyshield.agent.network.dto.AlertDto) -> Unit,
        reason: String = FullUpdateResultPolicy.REASON_SYSTEM_BLOCKED,
    ): BlockedAlertSendOutcome {
        if (originEnrollmentKey.isBlank() || targetVersion <= 0L) {
            return BlockedAlertSendOutcome.DISCARDED_STALE_ENROLLMENT
        }
        val current = readCurrentEnrollment()
        if (!FullUpdateResultPolicy.shouldSendBlockedForEnrollment(
                originEnrollmentKey = originEnrollmentKey,
                currentEnrollmentKey = current?.enrollmentKey,
                currentChildId = current?.childId,
                currentDeviceId = current?.deviceId,
                requireDeviceId = true,
            )
        ) {
            return BlockedAlertSendOutcome.DISCARDED_STALE_ENROLLMENT
        }
        val verified = requireNotNull(current)
        val childId = requireNotNull(verified.childId)
        val deviceId = requireNotNull(verified.deviceId)
        val payload = FullUpdateResultPolicy.buildBlockedAlert(
            childId = childId,
            deviceId = deviceId,
            targetVersion = targetVersion,
            reason = reason,
        )
        // Re-confirm ownership immediately before invoking network transport (#1752 note c).
        val preSend = readCurrentEnrollment()
        if (!FullUpdateResultPolicy.shouldSendBlockedForEnrollment(
                originEnrollmentKey = originEnrollmentKey,
                currentEnrollmentKey = preSend?.enrollmentKey,
                currentChildId = preSend?.childId,
                currentDeviceId = preSend?.deviceId,
                requireDeviceId = true,
            ) || preSend?.childId != childId || preSend.deviceId != deviceId
        ) {
            return BlockedAlertSendOutcome.DISCARDED_STALE_ENROLLMENT
        }
        return try {
            postAlert(payload)
            BlockedAlertSendOutcome.SENT
        } catch (_: Throwable) {
            val afterFailure = runCatching { readCurrentEnrollment() }.getOrNull()
            if (afterFailure != null && !FullUpdateResultPolicy.shouldSendBlockedForEnrollment(
                    originEnrollmentKey = originEnrollmentKey,
                    currentEnrollmentKey = afterFailure.enrollmentKey,
                    currentChildId = afterFailure.childId,
                    currentDeviceId = afterFailure.deviceId,
                    requireDeviceId = true,
                )
            ) {
                BlockedAlertSendOutcome.DISCARDED_STALE_ENROLLMENT
            } else {
                BlockedAlertSendOutcome.RETRY_TRANSIENT
            }
        }
    }

    internal suspend fun postForEnrollment(
        appContext: Context,
        originEnrollmentKey: String,
        targetVersion: Long,
        reason: String = FullUpdateResultPolicy.REASON_SYSTEM_BLOCKED,
    ): BlockedAlertSendOutcome = runCatching {
        withTimeout(DIRECT_TIMEOUT_MS) {
            val entry = EntryPointAccessors.fromApplication(appContext, WorkerEntryPoint::class.java)
            val settings = entry.agentSettings()
            val outcome = deliverForEnrollment(
                originEnrollmentKey = originEnrollmentKey,
                targetVersion = targetVersion,
                readCurrentEnrollment = {
                    BlockedAlertEnrollment(
                        enrollmentKey = settings.enrollmentKey(),
                        childId = settings.childId(),
                        deviceId = settings.deviceId(),
                    )
                },
                postAlert = { alert -> entry.apiService().postInternalAlert(alert) },
                reason = reason,
            )
            when (outcome) {
                BlockedAlertSendOutcome.SENT ->
                    Log.i(TAG, "update_blocked alert posted for build=$targetVersion")
                BlockedAlertSendOutcome.DISCARDED_STALE_ENROLLMENT ->
                    Log.i(TAG, "discarded stale update_blocked alert for build=$targetVersion after enrollment change")
                BlockedAlertSendOutcome.RETRY_TRANSIENT ->
                    Log.w(TAG, "direct update_blocked alert failed; queueing enrollment-bound retry")
            }
            outcome
        }
    }.getOrElse { err ->
        Log.w(TAG, "direct update_blocked alert timed out; queueing enrollment-bound retry", err)
        BlockedAlertSendOutcome.RETRY_TRANSIENT
    }
}

/** Unconstrained enrollment-bound WorkManager fallback retry for [UpdateBlockedNotifier] (#1704 / osra-security#146). */
class UpdateBlockedAlertWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        val targetVersion = inputData.getLong(KEY_TARGET_VERSION, 0L)
        val originEnrollmentKey = inputData.getString(KEY_ENROLLMENT_KEY)?.trim().orEmpty()
        if (targetVersion <= 0L || originEnrollmentKey.isEmpty()) return Result.success()
        val reason = inputData.getString(KEY_REASON) ?: FullUpdateResultPolicy.REASON_SYSTEM_BLOCKED
        val state = FullUpdateState(applicationContext)
        state.endBlockedAlertWait(originEnrollmentKey, targetVersion)
        if (!FullUpdateResultPolicy.blockedAlertStillNeeded(
                reason = reason,
                targetVersion = targetVersion,
                installedVersion = BuildConfig.VERSION_CODE.toLong(),
                declinedAlertedVersion = state.declinedAlertedVersion(),
            )
        ) {
            return Result.success()
        }
        val outcome = UpdateBlockedNotifier.postForEnrollment(
            applicationContext, originEnrollmentKey, targetVersion,
            // The text names the notification, so it asks again whether the phone can show one.
            if (reason == FullUpdateResultPolicy.REASON_SYSTEM_BLOCKED) {
                FullUpdateResultPolicy.blockedReason(FullUpdateNotice.isAvailable(applicationContext))
            } else {
                reason
            },
        )
        return if (FullUpdateResultPolicy.shouldRetryBlockedAttempt(
                retryTransient = outcome == BlockedAlertSendOutcome.RETRY_TRANSIENT,
                runAttemptCount = runAttemptCount,
            )
        ) {
            Result.retry()
        } else {
            // #1752 (note b): after MAX_BLOCKED_RETRY_ATTEMPTS (8) transient failures, the local
            // (enrollment, build) claim intentionally remains set; the server's 24 h overdue job
            // shares `fullUpdateAttentionDedupeKey` as the single-page backstop.
            Result.success()
        }
    }

    companion object {
        private const val KEY_TARGET_VERSION = "target_version"
        private const val KEY_ENROLLMENT_KEY = "enrollment_key"
        private const val MAX_ATTEMPTS = FullUpdateResultPolicy.MAX_BLOCKED_RETRY_ATTEMPTS
        private const val KEY_REASON = "blocked_reason"

        fun enqueue(context: Context, originEnrollmentKey: String, targetVersion: Long, reason: String, waitMs: Long = 0L) {
            if (targetVersion <= 0L || originEnrollmentKey.isBlank()) return
            val request = OneTimeWorkRequestBuilder<UpdateBlockedAlertWorker>()
                .setInitialDelay(waitMs, TimeUnit.MILLISECONDS)
                .setInputData(
                    workDataOf(
                        KEY_TARGET_VERSION to targetVersion,
                        KEY_ENROLLMENT_KEY to originEnrollmentKey.trim(),
                        KEY_REASON to reason,
                    ),
                )
                .setBackoffCriteria(BackoffPolicy.LINEAR, 30L, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(
                FullUpdateResultPolicy.blockedWorkName(originEnrollmentKey, targetVersion),
                ExistingWorkPolicy.KEEP,
                request,
            )
        }

        fun cancel(context: Context, originEnrollmentKey: String, targetVersion: Long) {
            if (targetVersion <= 0L || originEnrollmentKey.isBlank()) return
            runCatching {
                WorkManager.getInstance(context).cancelUniqueWork(
                    FullUpdateResultPolicy.blockedWorkName(originEnrollmentKey, targetVersion),
                )
            }
        }
    }
}
