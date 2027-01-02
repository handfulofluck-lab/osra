package com.familyshield.agent.update

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.os.Build
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import dagger.hilt.android.EntryPointAccessors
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
        if (state.waitsForInstallPermission() && !activity.packageManager.canRequestPackageInstalls()) {
            return showInstallPermission(activity, state.pendingVersion(), shownUpdate)
        }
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

    /** What the parent's alert asks for: open OSRA Kids, tap Continue. Back from Settings, the update goes on by itself. */
    private fun showInstallPermission(activity: Activity, version: Long, shownUpdate: String?): String? {
        val updateKey = "$version:permission"
        if (updateKey == shownUpdate || activity.isFinishing || activity.isDestroyed) return shownUpdate
        AlertDialog.Builder(activity)
            .setTitle(R.string.full_update_blocked_title)
            .setMessage(R.string.full_update_permission)
            .setPositiveButton(R.string.full_update_guide_continue) { _, _ ->
                runCatching { activity.startActivity(installPermissionSettings(activity)) }
                    .onFailure { android.util.Log.w("FullUpdate", "update_permission_settings_unavailable") }
            }
            .setNegativeButton(R.string.full_update_guide_not_now, null)
            .show()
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

    /** #1799: returns the Child Home "Update ready" card state using existing #1813 strings only. */
    fun readyUpdateCard(context: Context): ReadyUpdateCard? {
        if (FullUpdateConfig.forBuild() == null) return null
        val state = FullUpdateState(context)
        val installedVersion = BuildConfig.VERSION_CODE.toLong()
        val pendingVersion = state.pendingVersion(installedVersion)
        val retained = state.retainedUpdate()
        val retainedExists = retained != null && FullUpdater.retainedApkFile(context, retained).isFile
        val foreground = state.foregroundUpdate()
        val pairingKey = runCatching {
            EntryPointAccessors.fromApplication(context.applicationContext, WorkerEntryPoint::class.java)
                .agentSettings().enrollmentKeySync()
        }.getOrNull()
        val hasActiveRefusal = state.activeBackgroundInstallRefusal(pairingKey, Build.FINGERPRINT) != null
        if (!BackgroundInstallRefusalPolicy.shouldShowChildHomeUpdateCard(
                pendingVersion = pendingVersion,
                installedVersion = installedVersion,
                retained = retained,
                retainedFileExists = retainedExists,
                foregroundVersion = foreground?.version,
                foregroundAction = foreground?.action,
                hasActiveRefusal = hasActiveRefusal,
            )
        ) {
            return null
        }
        val activeRetained = requireNotNull(retained)
        return ReadyUpdateCard(
            targetVersion = activeRetained.versionCode,
            title = context.getString(R.string.full_update_blocked_title),
            body = context.getString(R.string.full_update_ready_body),
            buttonLabel = context.getString(R.string.full_update_guide_continue),
        )
    }

    /** #1799: launches the system installer handoff from the Child Home "Update ready" card. */
    fun launchReadyUpdate(activity: Activity) {
        if (FullUpdateConfig.forBuild() == null) return
        val state = FullUpdateState(activity)
        val action = state.foregroundUpdate()
        if (action?.action == FullUpdateState.FOREGROUND_CONFIRM) {
            val confirmation = FullUpdateInstallActivity.pendingConfirmation(activity, action.sessionId)
            if (confirmation != null) {
                runCatching { confirmation.send() }
                return
            }
        }
        val retained = state.retainedUpdate() ?: return
        if (retained.versionCode <= BuildConfig.VERSION_CODE.toLong()) return
        runCatching {
            activity.startActivity(FullUpdateInstallActivity.createIntent(activity, retained.versionCode))
        }
    }

    /** #1799: clears per-pairing refusal memory when the phone unpairs or re-pairs. */
    fun onPairingCleared(context: Context) {
        FullUpdateState(context).clearBackgroundInstallRefusal()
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
