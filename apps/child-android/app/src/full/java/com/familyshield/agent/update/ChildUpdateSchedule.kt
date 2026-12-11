package com.familyshield.agent.update

import android.content.Context
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import java.util.concurrent.TimeUnit

internal object ChildUpdateSchedule {
    private const val IMMEDIATE_UPDATE = "full_update_now"

    fun reportState(context: Context): ChildUpdateReport? =
        if (FullUpdateConfig.forBuild() == null) null
        else {
            val state = FullUpdateState(context)
            val pendingVersion = state.pendingVersion().takeIf { it > 0L }
            ChildUpdateReport(
                installPermission = context.packageManager.canRequestPackageInstalls(),
                stale = state.isStale(),
                pendingVersionCode = pendingVersion,
                pendingDetectedAtMs = if (pendingVersion != null) state.pendingDetectedAtMs() else null,
            )
        }

    fun schedule(context: Context) {
        if (FullUpdateConfig.forBuild() == null) return
        val constraints = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
        val work = WorkManager.getInstance(context)
        work.enqueueUniquePeriodicWork(
            "full_update_periodic",
            ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<FullUpdateWorker>(12, TimeUnit.HOURS)
                .setInitialDelay(12, TimeUnit.HOURS)
                .setConstraints(constraints)
                .build(),
        )
        work.enqueueUniqueWork(
            IMMEDIATE_UPDATE,
            ExistingWorkPolicy.KEEP,
            OneTimeWorkRequestBuilder<FullUpdateWorker>().setConstraints(constraints).build(),
        )
    }

    fun channelChanged(context: Context) {
        // Follow a running check so a channel switch cannot be dropped before its next periodic run.
        val constraints = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
        WorkManager.getInstance(context).enqueueUniqueWork(
            IMMEDIATE_UPDATE,
            ExistingWorkPolicy.APPEND_OR_REPLACE,
            OneTimeWorkRequestBuilder<FullUpdateWorker>().setConstraints(constraints).build(),
        )
    }
}
