package com.familyshield.agent.security

import android.content.Context
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.familyshield.agent.di.WorkerEntryPoint
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * #1419: uploads a PIN-authorized protection removal (`POST /v1/devices/:id/protection-removed`)
 * with normal device JWT auth, queuing offline and retrying until delivered once only.
 *
 * Enqueued ONLY from [GuardianAdminReceiver.onDisabled] when [ProtectionRemovedPolicy.shouldNotifyServer]
 * is true (`AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL` AND a parent PIN is configured).
 */
class ProtectionRemovedWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        val appContext = applicationContext
        val entry = EntryPointAccessors.fromApplication(appContext, WorkerEntryPoint::class.java)
        val settings = entry.agentSettings()
        val adminManager = entry.deviceAdminManager()
        val pinStore = entry.parentPinStore()
        val inputAtMs = inputData.getLong(KEY_REMOVED_AT_MS, 0L)

        val dispatcher = ProtectionRemovedDispatcher(
            readPendingAtMs = {
                val stored = TamperState.pendingProtectionRemovedAtMs(appContext)
                if (stored > 0L) stored else inputAtMs
            },
            clearPending = { TamperState.setPendingProtectionRemovedAt(appContext, 0L) },
            readLastSentAtMs = { TamperState.lastProtectionRemovedSentAtMs(appContext) },
            recordSentAtMs = { TamperState.setLastProtectionRemovedSentAt(appContext, it) },
            isPaired = { settings.isPaired() },
            readDeviceId = { settings.deviceId() },
            isPinConfigured = { pinStore.isConfigured() },
            isAdminActive = { adminManager.isAdminActive() },
        )

        val outcome = DISPATCH_MUTEX.withLock {
            dispatcher.dispatch { deviceId, payload ->
                entry.apiService().postProtectionRemoved(deviceId, payload)
            }
        }
        return when (outcome) {
            ProtectionRemovedDispatchOutcome.SENT -> {
                Log.i(TAG, "PIN-authorized protection-removed event delivered")
                Result.success()
            }
            ProtectionRemovedDispatchOutcome.ALREADY_DONE,
            ProtectionRemovedDispatchOutcome.DROP_NOT_PAIRED,
            ProtectionRemovedDispatchOutcome.DROP_PIN_NOT_CONFIGURED,
            ProtectionRemovedDispatchOutcome.DROP_ADMIN_REENABLED -> {
                Log.i(TAG, "protection-removed upload skipped ($outcome)")
                Result.success()
            }
            ProtectionRemovedDispatchOutcome.RETRY -> {
                Log.w(TAG, "protection-removed upload failed transiently; retrying")
                Result.retry()
            }
            ProtectionRemovedDispatchOutcome.PERMANENT_FAILURE -> {
                Log.w(TAG, "protection-removed upload permanently rejected; stopping retries")
                Result.failure()
            }
        }
    }

    companion object {
        private const val TAG = "FSProtectionRemoved"
        const val UNIQUE_WORK_NAME = "protection_removed_by_pin"
        const val KEY_REMOVED_AT_MS = "removed_at_ms"

        private val DISPATCH_MUTEX = Mutex()

        /**
         * Persists [removedAtMs] and enqueues expedited connected work under [UNIQUE_WORK_NAME]
         * so duplicate triggers coalesce and offline retries deliver once only.
         */
        fun enqueue(context: Context, removedAtMs: Long) {
            val appContext = context.applicationContext
            TamperState.setPendingProtectionRemovedAt(appContext, removedAtMs)
            val request = OneTimeWorkRequestBuilder<ProtectionRemovedWorker>()
                .setInputData(workDataOf(KEY_REMOVED_AT_MS to removedAtMs))
                .setConstraints(
                    Constraints.Builder()
                        .setRequiredNetworkType(NetworkType.CONNECTED)
                        .build(),
                )
                .setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(appContext).enqueueUniqueWork(
                UNIQUE_WORK_NAME,
                ExistingWorkPolicy.REPLACE,
                request,
            )
        }

        /** Cancels any queued offline removal notice (called when Device Admin is re-enabled). */
        fun cancel(context: Context) {
            WorkManager.getInstance(context.applicationContext).cancelUniqueWork(UNIQUE_WORK_NAME)
        }
    }
}
