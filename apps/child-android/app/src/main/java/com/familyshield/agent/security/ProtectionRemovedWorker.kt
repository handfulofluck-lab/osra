package com.familyshield.agent.security

import android.content.Context
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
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
 * Saved ONLY from [GuardianAdminReceiver.onDisabled] when [ProtectionRemovedPolicy.shouldNotifyServer]
 * is true (`AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL`, parent PIN configured, AND PIN verified).
 * The regular round queues a saved notice again when it has no job ([enqueueIfSaved]).
 * Reads exclusively from persisted [TamperState.pendingProtectionRemoved] with no work-input
 * fallback, so a cleared queue can never be revived.
 */
class ProtectionRemovedWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    /** The same as [com.familyshield.agent.commands.CommandPollWorker], also for a job that is already stored. */
    override suspend fun getForegroundInfo(): ForegroundInfo =
        com.familyshield.agent.commands.CommandPollWorker.jobNotice(applicationContext)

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
                ProtectionRemovedDispatchOutcome.RETRY,
                ProtectionRemovedDispatchOutcome.HOLD_ADMIN_ACTIVE_UNCONFIRMED,
                ProtectionRemovedDispatchOutcome.HOLD_ADMIN_UNKNOWN,
                ProtectionRemovedDispatchOutcome.HOLD_SUSPENDED,
                ProtectionRemovedDispatchOutcome.HOLD_LEGACY_BOUND -> {
                    Log.w(TAG, "protection-removed upload held/retrying ($outcome)")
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

            return DISPATCH_MUTEX.withLock {
                // Resolve pairing state, enrolment identity, and 3-way PIN status ONCE per dispatch
                // pass inside DISPATCH_MUTEX so a mid-dispatch state flip cannot drop a valid notice.
                // Note: this worker's existing 60-second linear backoff (Result.retry()) is governed
                // separately from ScanQueuePolicy's 48h / 8-attempt limits; no age or attempt cap is
                // applied here, and pending notices stay bound strictly by enrolment/drop safeguards.
                val decision = settings.classifyPairingState()
                val devId = runCatching { settings.deviceId() }.getOrNull()?.trim()
                val envKey = runCatching { settings.durableEnrollmentKey() }.getOrNull()?.trim()
                val setupDone = com.familyshield.agent.setup.SetupCompletionStore.isCompletedForDevice(appContext, devId)
                val pinStatus = pinStore.resolveStatus(deviceId = devId, setupCompletedOnce = setupDone)

                val dispatcher = ProtectionRemovedDispatcher(
                    readPending = { TamperState.pendingProtectionRemoved(appContext) },
                    clearPendingIfMatches = { TamperState.clearPendingProtectionRemovedIfMatches(appContext, it) },
                    isEventDelivered = { enrollmentKey, eventId ->
                        TamperState.isProtectionRemovedEventDelivered(appContext, enrollmentKey, eventId)
                    },
                    isEventRejected = { enrollmentKey, eventId ->
                        TamperState.isProtectionRemovedEventRejected(appContext, enrollmentKey, eventId)
                    },
                    recordSentAndClearIfMatches = { delivered ->
                        val activeEnrollmentKey = runCatching { settings.durableEnrollmentKey() }.getOrNull()
                        TamperState.recordProtectionRemovedSentIfMatches(appContext, delivered, activeEnrollmentKey)
                    },
                    recordRejectedAndClearIfMatches = { rejected ->
                        val activeEnrollmentKey = runCatching { settings.durableEnrollmentKey() }.getOrNull()
                        TamperState.recordProtectionRemovedRejectedIfMatches(appContext, rejected, activeEnrollmentKey)
                    },
                    markObservedInactiveIfMatches = {
                        TamperState.markPendingProtectionRemovedObservedInactiveIfMatches(appContext, it)
                    },
                    isPaired = { decision.canSignAndUpload },
                    readDeviceId = { devId },
                    readEnrollmentKey = { envKey },
                    isAdminActive = { !fromOnDisabled && adminManager.isAdminActive() },
                    fromOnDisabled = fromOnDisabled,
                    readPinStatus = { pinStatus },
                    readPairingState = { decision.state },
                    confirmPreSend = { pending -> settings.confirmProtectionRemovedPreSend(pending) },
                )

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
            if (pending.atMs <= 0L || pending.enrollmentKey.isBlank() || pending.deviceId.isBlank() || pending.eventId.isBlank()) {
                return
            }
            TamperState.setPendingProtectionRemoved(appContext, pending)
            queue(appContext, ExistingWorkPolicy.REPLACE)
        }

        /** For the regular round: a saved notice without a job gets one again. A job that waits stays as it is. */
        fun enqueueIfSaved(context: Context) {
            val appContext = context.applicationContext
            if (TamperState.pendingProtectionRemoved(appContext) != null) queue(appContext, ExistingWorkPolicy.KEEP)
        }

        private fun queue(appContext: Context, existing: ExistingWorkPolicy) {
            val request = OneTimeWorkRequestBuilder<ProtectionRemovedWorker>()
                .apply {
                    if (AccessibilityRecoveryPolicy.shouldUseExpeditedWork(0L)) {
                        setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
                    }
                }
                // #1658: no network constraint (it could stall for hours with OSRA's VPN up). RETRY never gives up,
                // and linear backoff keeps the next try within minutes of a reconnect.
                .setBackoffCriteria(BackoffPolicy.LINEAR, 60, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(appContext).enqueueUniqueWork(
                UNIQUE_WORK_NAME,
                existing,
                request,
            )
        }

        /** Cancels any queued offline removal notice (called on admin re-enable or unpair/re-pair). */
        fun cancel(context: Context) {
            WorkManager.getInstance(context.applicationContext).cancelUniqueWork(UNIQUE_WORK_NAME)
        }
    }
}
