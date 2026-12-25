package com.familyshield.agent.social

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.familyshield.agent.di.WorkerEntryPoint
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.TimeUnit

/**
 * Plan 2.6: drains the durable scan queue under a network constraint — a one-shot with backoff after
 * a flush that left rows behind, and a 15-minute periodic sweep as the backstop (after a reboot, after
 * the process was killed with rows still queued).
 */
class ScanFlushWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        return try {
            val entry = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
            val queue = entry.socialScanQueue()
            runCatching { queue.flush() }
            if (queue.pendingCount() > 0 && runAttemptCount < 5) Result.retry() else Result.success()
        } finally {
            com.familyshield.agent.recovery.WorkerHeartbeat.recordWorkerCompleted()
        }
    }

    companion object {
        const val WORK_NAME: String = "scan_flush"
        // #1658: renamed from "scan_flush_retry", whose old network-constrained work WorkScheduler cancels.
        private const val RETRY_NAME: String = "scan_flush_retry_v2"
        /** #1453: minimum WorkManager backoff so transient open-chat upload hiccups recover in seconds instead of minutes. */
        const val INITIAL_RETRY_BACKOFF_SECONDS: Long = 10L

        /**
         * One retry pass with backoff; a second request while one is queued is a no-op. No network constraint
         * (#1658): the pass tries the upload and backs off on failure.
         */
        fun scheduleRetry(context: Context) {
            WorkManager.getInstance(context).enqueueUniqueWork(
                RETRY_NAME,
                ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<ScanFlushWorker>()
                    .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, INITIAL_RETRY_BACKOFF_SECONDS, TimeUnit.SECONDS)
                    .build(),
            )
        }

        /** Cancels any pending one-shot scan retry work (called on unpair / re-pair / consent pause). */
        fun cancelRetry(context: Context) {
            WorkManager.getInstance(context).cancelUniqueWork(RETRY_NAME)
        }

        /** The periodic backstop, registered with the other periodic work in WorkScheduler. */
        fun schedulePeriodic(context: Context) {
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                WORK_NAME,
                // UPDATE, not KEEP (#1658): replaces the network constraint on work an older build enqueued.
                ExistingPeriodicWorkPolicy.UPDATE,
                PeriodicWorkRequestBuilder<ScanFlushWorker>(15, TimeUnit.MINUTES).build(),
            )
        }
    }
}
