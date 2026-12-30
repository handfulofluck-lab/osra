package com.familyshield.agent.setup

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.familyshield.agent.di.WorkerEntryPoint
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.TimeUnit

/**
 * ADR-0098: sends the state of the phone's permissions when Device admin went off or on, and once more when the server's
 * 10 minutes are over. Without that last one a parent would hear that Device admin is still off only with the next regular
 * report. The job survives a restart.
 */
class BatteryWayOutReportWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        val sent = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
            .usageReporter()
            .reportCapabilities()
        return if (sent || runAttemptCount >= MAX_RETRIES) Result.success() else Result.retry()
    }

    companion object {
        internal const val NOW = "battery_way_out_report"
        internal const val LATER = "battery_way_out_report_after_pause"

        /** A little after the 10 minutes, so that the server's pause is over. */
        internal const val LATER_MS = 10 * 60_000L + 15_000L

        /** After that the regular report carries the same state. */
        private const val MAX_RETRIES = 10

        fun now(context: Context) = enqueue(context, NOW, 0L)

        fun later(context: Context) = enqueue(context, LATER, LATER_MS)

        fun cancelLater(context: Context) {
            runCatching { WorkManager.getInstance(context).cancelUniqueWork(LATER) }
        }

        /** No network constraint: see `TamperAlertWorker.enqueue` (#1658). */
        private fun enqueue(context: Context, name: String, delayMs: Long) {
            runCatching {
                WorkManager.getInstance(context).enqueueUniqueWork(
                    name,
                    ExistingWorkPolicy.REPLACE,
                    OneTimeWorkRequestBuilder<BatteryWayOutReportWorker>()
                        .setInitialDelay(delayMs, TimeUnit.MILLISECONDS)
                        .setBackoffCriteria(BackoffPolicy.LINEAR, 30, TimeUnit.SECONDS)
                        .build(),
                )
            }
        }
    }
}
