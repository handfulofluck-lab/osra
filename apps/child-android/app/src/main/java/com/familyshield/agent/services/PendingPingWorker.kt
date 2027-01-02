package com.familyshield.agent.services

import android.content.Context
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.familyshield.agent.di.WorkerEntryPoint
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException

/** Flushes Room-persisted location pings to the backend whenever the network is available. */
class PendingPingWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    /** Uploads what waits; retries on failure so nothing is dropped. During a pause it waits ([PositionUploads.flush]). */
    override suspend fun doWork(): Result {
        return try {
            val deps = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
            val failed = try {
                deps.positionUploads().flush() == PositionUploads.Outcome.FAILED
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                true
            }
            if (!failed) Result.success() else if (runAttemptCount < 3) Result.retry() else Result.failure()
        } finally {
            com.familyshield.agent.recovery.WorkerHeartbeat.recordWorkerCompleted()
        }
    }

    companion object {
        /** Unique work name for the periodic pending-ping flush. */
        const val WORK_NAME: String = "pending_ping_flush"

        /**
         * Enqueues a 30-min flush job. No network constraint and UPDATE, not KEEP (#1658): an empty queue returns
         * at once, and a phone that updates drops the constraint an older build put on this work.
         */
        fun schedule(context: Context) {
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                WORK_NAME,
                ExistingPeriodicWorkPolicy.UPDATE,
                PeriodicWorkRequestBuilder<PendingPingWorker>(30, TimeUnit.MINUTES).build(),
            )
        }
    }
}
