package com.familyshield.agent.security

import android.content.Context
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.WorkManager
import androidx.work.WorkerParameters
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
 * is true (`AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL`, parent PIN configured, AND PIN verified).
 * Reads exclusively from persisted [TamperState.pendingProtectionRemoved] with no work-input
 * fallback, so a cleared queue can never be revived.
 */
class ProtectionRemovedWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        return try {
            val outcome = dispatchNow(applicationContext)
            when (outcome) {
                ProtectionRemovedDispatchOutcome.SENT -> {
                    Log.i(TAG, "PIN-authorized protection-removed event delivered")
                    Result.success()
                }
                ProtectionRemovedDispatchOutcome.ALREADY_DONE,
                ProtectionRemovedDispatchOutcome.DROP_NOT_PAIRED,
                ProtectionRemovedDispatchOutcome.DROP_ENROLLMENT_MISMATCH,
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
        } finally {
            com.familyshield.agent.recovery.WorkerHeartbeat.recordWorkerCompleted()
        }
    }

    companion object {
        private const val TAG = "FSProtectionRemoved"
        const val UNIQUE_WORK_NAME = "protection_removed_by_pin"

        private val DISPATCH_MUTEX = Mutex()

        /**
         * One once-only delivery attempt from the persisted pending record. Used by [doWork] and, since
         * Ahmed's 1499 fail 5, straight from [GuardianAdminReceiver.onDisabled]: an uninstall follows within
         * seconds and drops the queued job, so the first attempt cannot wait for WorkManager.
         *
         * [fromOnDisabled]: AOSP removes the admin only after the `DEVICE_ADMIN_DISABLED` broadcast is
         * handled, so `isAdminActive()` can still read true inside `onDisabled`. That broadcast is itself the
         * proof the admin is going, so the re-enabled check is skipped there; it would clear the record.
         */
        suspend fun dispatchNow(context: Context, fromOnDisabled: Boolean = false): ProtectionRemovedDispatchOutcome {
            val appContext = context.applicationContext
            val entry = EntryPointAccessors.fromApplication(appContext, WorkerEntryPoint::class.java)
            val settings = entry.agentSettings()
            val adminManager = entry.deviceAdminManager()
            val pinStore = entry.parentPinStore()

            val dispatcher = ProtectionRemovedDispatcher(
                readPending = { TamperState.pendingProtectionRemoved(appContext) },
                clearPendingIfMatches = { TamperState.clearPendingProtectionRemovedIfMatches(appContext, it) },
                readLastSentAtMs = { TamperState.lastProtectionRemovedSentAtMs(appContext) },
                recordSentAndClearIfMatches = { TamperState.recordProtectionRemovedSentIfMatches(appContext, it) },
                isPaired = { settings.isPaired() },
                readDeviceId = { settings.deviceId() },
                readEnrollmentKey = { settings.enrollmentKey() },
                isPinConfigured = { pinStore.isConfigured() },
                isAdminActive = { !fromOnDisabled && adminManager.isAdminActive() },
            )

            return DISPATCH_MUTEX.withLock {
                dispatcher.dispatch { deviceId, payload ->
                    entry.apiService().postProtectionRemoved(deviceId, payload)
                }
            }
        }

        /**
         * Persists [pending] bound to the originating enrolment and enqueues expedited
         * work under [UNIQUE_WORK_NAME] so duplicate triggers coalesce and offline retries deliver
         * once only. Carries no input-data timestamp fallback so clearing [TamperState] is final.
         */
        fun enqueue(context: Context, pending: PendingProtectionRemoved) {
            val appContext = context.applicationContext
            if (pending.atMs <= 0L || pending.enrollmentKey.isBlank() || pending.deviceId.isBlank()) {
                return
            }
            TamperState.setPendingProtectionRemoved(appContext, pending)
            val request = OneTimeWorkRequestBuilder<ProtectionRemovedWorker>()
                .setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
                // #1658: no network constraint (it could stall for hours with OSRA's VPN up). RETRY never gives up,
                // and linear backoff keeps the next try within minutes of a reconnect.
                .setBackoffCriteria(BackoffPolicy.LINEAR, 60, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(appContext).enqueueUniqueWork(
                UNIQUE_WORK_NAME,
                ExistingWorkPolicy.REPLACE,
                request,
            )
        }

        /** Cancels any queued offline removal notice (called on admin re-enable or unpair/re-pair). */
        fun cancel(context: Context) {
            WorkManager.getInstance(context.applicationContext).cancelUniqueWork(UNIQUE_WORK_NAME)
        }
    }
}
