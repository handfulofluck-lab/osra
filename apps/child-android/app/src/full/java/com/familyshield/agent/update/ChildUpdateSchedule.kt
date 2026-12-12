package com.familyshield.agent.update

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import com.familyshield.agent.R
import java.util.concurrent.TimeUnit

internal object ChildUpdateSchedule {
    // #1658: renamed from "full_update_now". Work an older build enqueued under the old name carries a network
    // constraint and can stall forever with OSRA's VPN up; KEEP would then never queue a new check.
    private const val IMMEDIATE_UPDATE = "full_update_now_v2"
    private const val LEGACY_IMMEDIATE_UPDATE = "full_update_now"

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

    fun resumePending(context: Context) {
        if (FullUpdateConfig.forBuild() == null || !context.packageManager.canRequestPackageInstalls()) return
        val store = FullUpdateState(context)
        val version = store.pendingVersion()
        if (version <= 0 || !store.mayInstall(version, System.currentTimeMillis(), outstandingSession = false)) return
        runCatching {
            WorkManager.getInstance(context).enqueueUniqueWork(
                IMMEDIATE_UPDATE,
                ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<FullUpdateWorker>().build(),
            )
        }.onFailure { android.util.Log.w("FullUpdate", "update_resume_enqueue_failed") }
    }

    fun showForegroundUpdate(activity: Activity, shownUpdate: String?): String? {
        resumePending(activity)
        val state = FullUpdateState(activity)
        val action = state.foregroundUpdate() ?: return shownUpdate
        val updateKey = "${action.version}:${action.action}"
        if (updateKey == shownUpdate || activity.isFinishing || activity.isDestroyed) return shownUpdate
        val dialog = AlertDialog.Builder(activity).setTitle(R.string.full_update_blocked_title)
        when (action.action) {
            FullUpdateState.FOREGROUND_CONFIRM -> {
                val confirmation = FullUpdateInstallActivity.pendingConfirmation(activity, action.sessionId)
                    ?: return shownUpdate
                dialog.setMessage(R.string.full_update_ready_body)
                    .setPositiveButton(R.string.full_update_guide_continue) { _, _ -> runCatching { confirmation.send() } }
                    .setNegativeButton(R.string.full_update_guide_not_now, null)
            }
            FullUpdateState.FOREGROUND_RETRY, FullUpdateState.FOREGROUND_VERIFICATION_REFUSED -> {
                val verifierRefused = action.action == FullUpdateState.FOREGROUND_VERIFICATION_REFUSED
                dialog.setMessage(
                    if (verifierRefused) R.string.full_update_verification_refused else R.string.full_update_ready_body,
                )
                if (state.retainedUpdate()?.versionCode == action.version) {
                    dialog.setPositiveButton(R.string.full_update_guide_continue) { _, _ ->
                        activity.startActivity(FullUpdateInstallActivity.createIntent(activity, action.version))
                    }.setNegativeButton(R.string.full_update_guide_not_now, null)
                } else if (verifierRefused) {
                    dialog.setPositiveButton(android.R.string.ok, null)
                } else {
                    return shownUpdate
                }
            }
            else -> return shownUpdate
        }
        dialog.show()
        return updateKey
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
