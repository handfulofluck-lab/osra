package com.familyshield.agent.commands

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import com.familyshield.agent.R
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.services.IdleCadence
import com.familyshield.agent.services.LocationService
import com.familyshield.agent.services.PositionUploads
import dagger.hilt.android.EntryPointAccessors

/**
 * WorkManager wiring for the command poll (§14.2) and the fallback of a push wake-up (#319,
 * Decision 2). The fetch itself is [CommandPoller.pollOnce] — the same call the in-process wake-up
 * makes — so this worker only decides *when* it runs (the 15-minute periodic backstop job, or a
 * one-shot expedited [requestFetchNow]) and *what a failure means* (up to three retries).
 *
 * Roadmap 5.8 (#353): the periodic run is skipped while [LocationService] is running, since that
 * service polls on the server's cadence ([IdleCadence.workerShouldPoll]); a run [requestFetchNow]
 * enqueued carries [KEY_WAKE] and always fetches.
 */
class CommandPollWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    /** Runs one poll pass; a failed fetch is retried up to three attempts, then fails the work. */
    override suspend fun doWork(): Result {
        return try {
            recoverBeforePoll { com.familyshield.agent.recovery.ServiceRecovery.run(applicationContext) }
            val wake = inputData.getBoolean(KEY_WAKE, false)
            if (!IdleCadence.workerShouldPoll(
                    locationServiceRunning = LocationService.isServiceRunning,
                    foregroundHostRunning = com.familyshield.agent.services.ForegroundCommandHost.isPollingActive,
                    wake = wake,
                )
            ) return Result.success()
            val entryPoint = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
            try {
                entryPoint.commandPoller().pollOnce()
                // #2335: the phone is awake now, and the service's own loop may be standing still.
                PositionUploads.afterContact(entryPoint.positionUploads()) {
                    entryPoint.agentSettings().recordLocationFix(System.currentTimeMillis())
                }
                Result.success()
            } catch (e: Exception) {
                Log.w(TAG, "command poll failed: ${e.javaClass.simpleName}")
                if (runAttemptCount < 3) Result.retry() else Result.failure()
            }
        } finally {
            com.familyshield.agent.recovery.WorkerHeartbeat.recordWorkerCompleted()
        }
    }

    /**
     * Expedited work runs as a foreground service below Android 12, and WorkManager refuses a worker
     * that cannot describe its notification. Only [requestFetchNow] takes this path; the 15-minute
     * periodic poll is never expedited. The channel is created here because the worker has no
     * `onCreate` and the wake may be the process's first work.
     */
    override suspend fun getForegroundInfo(): ForegroundInfo = jobNotice(applicationContext)

    companion object {
        /** The one quiet notification for every expedited job below Android 12. From Android 12 on it isn't shown. */
        internal fun jobNotice(context: Context): ForegroundInfo {
            context.getSystemService(NotificationManager::class.java)
                ?.createNotificationChannel(
                    NotificationChannel(
                        WAKE_CHANNEL,
                        context.getString(R.string.notification_channel_command_checks),
                        NotificationManager.IMPORTANCE_LOW,
                    ),
                )
            val notification = NotificationCompat.Builder(context, WAKE_CHANNEL)
                .setSmallIcon(R.drawable.ic_stat_osra)
                .setContentTitle(context.getString(R.string.app_name))
                .setContentText(context.getString(R.string.notification_checking_commands))
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .setOngoing(true)
                .build()
            return ForegroundInfo(WAKE_NOTIFICATION_ID, notification)
        }

        /** Unique work name for the periodic command poll. */
        const val WORK_NAME: String = "command_poll"

        /**
         * Unique work name for the one-shot fetch a push wake-up enqueues. Distinct from [WORK_NAME]
         * because WorkManager's unique-name space is shared: enqueuing one-shot work under
         * `command_poll` would collide with (and replace) the periodic poll itself.
         */
        // #1658: renamed from "command_poll_wake", whose old network-constrained work WorkScheduler cancels.
        const val WAKE_WORK_NAME: String = "command_poll_wake_v2"

        /** Input-data flag set by [requestFetchNow]: a push woke this run, so it fetches even while [LocationService] runs. */
        const val KEY_WAKE: String = "wake"

        private const val TAG: String = "CommandPollWorker"

        internal fun recoverBeforePoll(
            runRecovery: () -> com.familyshield.agent.recovery.ServiceRecoveryPolicy.Plan,
        ): com.familyshield.agent.recovery.ServiceRecoveryPolicy.Plan? =
            runCatching { runRecovery() }
                .onFailure { Log.w(TAG, "service recovery before command poll failed: ${it.javaClass.simpleName}") }
                .getOrNull()
        private const val WAKE_CHANNEL: String = "command_poll_wake"
        private const val WAKE_NOTIFICATION_ID: Int = 44

        /**
         * The wake-up fallback: runs the poll in a worker when the in-process attempt could not run
         * (#319, Decision 2).
         *
         * Expedited, so a high-priority push is not queued behind Doze, with WorkManager's
         * `RUN_AS_NON_EXPEDITED` fallback when the expedited quota is spent. `KEEP` rather than
         * `REPLACE`: a burst of pushes collapses into the one pending/running fetch (it drains the
         * whole queue anyway), and the fallback must not cancel a fetch that is already under way.
         * No network constraint (#1658): with OSRA's VPN up, Android can leave a constrained job waiting for hours
         * while the phone is online. A fetch that fails offline retries with backoff instead.
         */
        fun requestFetchNow(context: Context) {
            WorkManager.getInstance(context).enqueueUniqueWork(
                WAKE_WORK_NAME,
                ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<CommandPollWorker>()
                    .setInputData(workDataOf(KEY_WAKE to true))
                    .setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
                    .build(),
            )
        }
    }
}
