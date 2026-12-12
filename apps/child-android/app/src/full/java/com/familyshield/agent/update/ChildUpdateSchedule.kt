package com.familyshield.agent.update

import android.content.Context
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import java.util.concurrent.TimeUnit

internal object ChildUpdateSchedule {
    // #1658: renamed from "full_update_now". Work an older build enqueued under the old name carries a network
    // constraint and can stall forever with OSRA's VPN up; KEEP would then never queue a new check.
    private const val IMMEDIATE_UPDATE = "full_update_now_v2"
    private const val LEGACY_IMMEDIATE_UPDATE = "full_update_now"

    fun reportState(context: Context): ChildUpdateReport? =
        if (FullUpdateConfig.channelForBuild() == null) null
        else {
            val state = FullUpdateState(context)
            val pendingVersion = state.pendingVersion().takeIf { it > 0L }
            ChildUpdateReport(
                installPermission = context.packageManager.canRequestPackageInstalls(),
                stale = state.isStale(),
                pendingVersionCode = pendingVersion,
                pendingDetectedAtMs = if (pendingVersion != null) state.pendingDetectedAtMs() else null,
                update = state.updateReport(),
            )
        }

    fun schedule(context: Context) {
        if (FullUpdateConfig.forBuild() == null) return
        // #1658: no network constraint; FullUpdateWorker retries a failed check itself.
        val work = WorkManager.getInstance(context)
        work.cancelUniqueWork(LEGACY_IMMEDIATE_UPDATE)
        work.enqueueUniquePeriodicWork(
            "full_update_periodic",
            // UPDATE, not KEEP (#1658): replaces the network constraint on work an older build enqueued.
            ExistingPeriodicWorkPolicy.UPDATE,
            PeriodicWorkRequestBuilder<FullUpdateWorker>(12, TimeUnit.HOURS)
                .setInitialDelay(12, TimeUnit.HOURS)
                .build(),
        )
        work.enqueueUniqueWork(
            IMMEDIATE_UPDATE,
            ExistingWorkPolicy.KEEP,
            OneTimeWorkRequestBuilder<FullUpdateWorker>().build(),
        )
    }

    fun channelChanged(context: Context) {
        // Follow a running check so a channel switch cannot be dropped before its next periodic run.
        WorkManager.getInstance(context).enqueueUniqueWork(
            IMMEDIATE_UPDATE,
            ExistingWorkPolicy.APPEND_OR_REPLACE,
            OneTimeWorkRequestBuilder<FullUpdateWorker>().build(),
        )
    }

    /** #1704: triggers an immediate update check when a retained APK is missing or fails re-verification on tap. */
    fun requestImmediate(context: Context) {
        if (FullUpdateConfig.forBuild() == null) return
        WorkManager.getInstance(context).enqueueUniqueWork(
            IMMEDIATE_UPDATE,
            ExistingWorkPolicy.APPEND_OR_REPLACE,
            OneTimeWorkRequestBuilder<FullUpdateWorker>().build(),
        )
    }
}
