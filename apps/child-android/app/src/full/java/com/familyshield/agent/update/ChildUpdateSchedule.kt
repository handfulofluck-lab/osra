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
    fun reportState(context: Context): ChildUpdateReport? =
        if (FullUpdateConfig.forBuild() == null) null
        else ChildUpdateReport(
            installPermission = context.packageManager.canRequestPackageInstalls(),
            stale = FullUpdateState(context).isStale(),
        )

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
            "full_update_now",
            ExistingWorkPolicy.KEEP,
            OneTimeWorkRequestBuilder<FullUpdateWorker>().setConstraints(constraints).build(),
        )
    }
}
