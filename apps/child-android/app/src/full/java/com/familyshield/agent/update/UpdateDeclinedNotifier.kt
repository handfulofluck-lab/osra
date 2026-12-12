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
 * #1704: delivers the immediate `update_blocked` parent alert when background Child Full
 * installation fails for a system/OEM reason (e.g. MIUI `PKMSImpl: Permission denied` before any
 * confirmation prompt). Uses the same direct-POST-first + unconstrained WorkManager retry pattern
 * and enforces the one-alert-per-version rule locally via [FullUpdateState] and server-side via
 * `dedupeKey`.
 */
internal object UpdateBlockedNotifier {
    private const val DIRECT_TIMEOUT_MS = 4_000L
    private const val TAG = "UpdateBlockedNotifier"
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    fun reportBlocked(context: Context, targetVersion: Long) {
        val appContext = context.applicationContext
        val state = FullUpdateState(appContext)
        val effectiveVersion = if (targetVersion > 0L) targetVersion else state.pendingVersion()
        if (!state.claimBlockedAlert(effectiveVersion)) return

        scope.launch {
            val posted = postNow(appContext, effectiveVersion)
            if (!posted) {
                UpdateBlockedAlertWorker.enqueue(appContext, effectiveVersion)
            }
        }
    }

    internal suspend fun postNow(appContext: Context, targetVersion: Long): Boolean =
        runCatching {
            withTimeout(DIRECT_TIMEOUT_MS) {
                val entry = EntryPointAccessors.fromApplication(appContext, WorkerEntryPoint::class.java)
                val settings = entry.agentSettings()
                val childId = settings.childId() ?: return@withTimeout true
                val deviceId = settings.deviceId()
                entry.apiService().postInternalAlert(
                    FullUpdateResultPolicy.buildBlockedAlert(
                        childId = childId,
                        deviceId = deviceId,
                        targetVersion = targetVersion,
                    ),
                )
                Log.i(TAG, "update_blocked alert posted for build=$targetVersion")
                true
            }
        }.onFailure { err ->
            Log.w(TAG, "direct update_blocked alert failed; queueing retry", err)
        }.getOrDefault(false)
}

/** Unconstrained WorkManager fallback retry for [UpdateBlockedNotifier] (#1704). */
class UpdateBlockedAlertWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        val targetVersion = inputData.getLong(KEY_TARGET_VERSION, 0L)
        if (targetVersion <= 0L) return Result.success()
        val posted = UpdateBlockedNotifier.postNow(applicationContext, targetVersion)
        return if (posted || runAttemptCount >= MAX_ATTEMPTS) Result.success() else Result.retry()
    }

    companion object {
        private const val KEY_TARGET_VERSION = "target_version"
        private const val MAX_ATTEMPTS = 8

        fun enqueue(context: Context, targetVersion: Long) {
            if (targetVersion <= 0L) return
            val request = OneTimeWorkRequestBuilder<UpdateBlockedAlertWorker>()
                .setInputData(workDataOf(KEY_TARGET_VERSION to targetVersion))
                .setBackoffCriteria(BackoffPolicy.LINEAR, 30L, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(
                "update_blocked_$targetVersion",
                ExistingWorkPolicy.KEEP,
                request,
            )
        }
    }
}
