package com.familyshield.agent.setup

import android.content.Context
import android.util.Log
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.familyshield.agent.di.WorkerEntryPoint
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.TimeUnit

/**
 * Issue #1636: delayed post-update battery-exemption re-check.
 *
 * On Xiaomi/MIUI (Ahmed's Redmi capture, osra-security#78 comment 7551266803), PowerKeeper briefly
 * adds OSRA's UID to `deviceidle` during `install -r` (`t+0s`) and removes it ~5 seconds later
 * (`t+5s`). A single read inside `MY_PACKAGE_REPLACED` can land inside that transient window.
 *
 * Scheduling this one-shot worker 15 seconds after a genuine package replace re-runs
 * [BatteryExemptionWatchdog.checkAndNotify] once PowerKeeper has settled:
 * - No network constraint (#1658): the child-phone notice must fire even offline.
 * - If the drop is detected, triggers an immediate best-effort capability upload so the Parent sees
 *   "battery missing" right away instead of waiting for the next periodic poll.
 */
class BatteryExemptionRecheckWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        val entry = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
        val result = runCatching {
            BatteryExemptionWatchdog.checkAndNotify(
                applicationContext,
                entry.agentSettings(),
                BatteryExemptionWatchdog.REASON_POST_UPDATE_SETTLED,
            )
        }.onFailure {
            Log.e(TAG, "post-update settled battery check failed", it)
        }.getOrNull()

        if (result != null &&
            (result.noticeAction == BatteryExemptionNoticeAction.NOTIFY ||
                result.verdict == BatteryExemptionVerdict.DROPPED)
        ) {
            runCatching { entry.usageReporter().reportCapabilitiesIfChanged() }
        }
        return Result.success()
    }

    companion object {
        const val WORK_NAME: String = "battery_exemption_post_update_recheck"
        const val POST_UPDATE_DELAY_SECONDS: Long = 15L
        private const val TAG = "BatteryExemption"

        /**
         * Enqueues the post-update settled re-check. Deliberately carries NO network constraint
         * (#1658) so the local child-phone notification posts even if the phone updated offline.
         */
        fun schedulePostUpdate(context: Context) {
            val request = OneTimeWorkRequestBuilder<BatteryExemptionRecheckWorker>()
                .setInitialDelay(POST_UPDATE_DELAY_SECONDS, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(
                WORK_NAME,
                ExistingWorkPolicy.REPLACE,
                request,
            )
        }
    }
}
