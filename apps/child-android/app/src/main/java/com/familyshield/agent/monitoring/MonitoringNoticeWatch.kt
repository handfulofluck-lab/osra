package com.familyshield.agent.monitoring

import android.content.Context
import android.os.PowerManager
import android.util.Log
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.security.TamperAlertWorker
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.telemetry.TelemetryWorker
import dagger.hilt.android.EntryPointAccessors

/**
 * osra-security#219: keeps the notice up, notices when it can no longer be shown, and tells the parent and the child
 * once per loss. Every trigger (Android's own broadcast, the service starting, the telemetry tick, OSRA opened) calls
 * [check], so they cannot disagree.
 */
object MonitoringNoticeWatch {

    private const val TAG = "MonitoringNotice"
    private const val PREFS = "monitoring_notice"
    private const val KEY_OFF_SINCE = "off_since_ms"
    private const val KEY_ALERTED_FOR = "alerted_for_ms"
    private const val WORK_REPORT = "telemetry_monitoring_notice"

    /** The last answer, for the text checks that run on every screen change. False until the first [check]. */
    @Volatile
    var noticeVisible: Boolean = false
        private set

    private fun prefs(context: Context) = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** When the present loss was first seen, or null while the notice can be shown. */
    fun offSinceMs(context: Context): Long? = prefs(context).getLong(KEY_OFF_SINCE, 0L).takeIf { it > 0L }

    /** @return true when the notice can be shown. */
    @Synchronized
    fun check(context: Context, reason: String): Boolean {
        val app = context.applicationContext
        val settings = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java).agentSettings()
        val canShow = MonitoringNotice.canShow(app)
        noticeVisible = canShow
        if (!settings.isPairedSync()) {
            onPairingCleared(app)
            return canShow
        }
        if (canShow) MonitoringNotice.show(app)
        val store = prefs(app)
        val before = MonitoringNoticePolicy.Record(store.getLong(KEY_OFF_SINCE, 0L), store.getLong(KEY_ALERTED_FOR, 0L))
        val deviceId = settings.deviceIdSync()
        SetupCompletionStore.seedUpgradeLatchIfNeeded(app, deviceId)
        val step = MonitoringNoticePolicy.next(
            record = before,
            canShow = canShow,
            setupComplete = SetupCompletionStore.isCompletedForDevice(app, deviceId),
            nowMs = System.currentTimeMillis(),
        )
        if (step.record != before) {
            store.edit()
                .putLong(KEY_OFF_SINCE, step.record.offSinceMs)
                .putLong(KEY_ALERTED_FOR, step.record.alertedForMs)
                .commit()
        }
        if (step.changed) {
            Log.i(TAG, "notice can be shown: $canShow ($reason)")
            runCatching {
                WorkManager.getInstance(app).enqueueUniqueWork(
                    WORK_REPORT, ExistingWorkPolicy.REPLACE, OneTimeWorkRequestBuilder<TelemetryWorker>().build(),
                )
            }.onFailure { Log.w(TAG, "could not enqueue the report", it) }
        }
        if (step.tellParentAndChild) {
            runCatching {
                TamperAlertWorker.enqueue(app, TamperAlertWorker.TYPE_NOTIFICATIONS_OFF, eventAtMs = step.record.offSinceMs)
            }.onFailure { Log.w(TAG, "could not enqueue the alert", it) }
            askChild(app)
        }
        return canShow
    }

    /** The notice and the record of a loss belong to the pairing. */
    fun onPairingCleared(context: Context) {
        runCatching { prefs(context).edit().clear().commit() }
        MonitoringNotice.cancel(context)
    }

    /** Never over a lock, and not on a dark screen: the prompt also opens when OSRA Kids is opened. */
    private fun askChild(context: Context) {
        if (LockState.isActive(context)) return
        if (context.getSystemService(PowerManager::class.java)?.isInteractive != true) return
        runCatching { context.startActivity(NotificationsOffActivity.intent(context)) }
            .onFailure { Log.w(TAG, "could not open the notifications screen", it) }
    }

    /** For OSRA Kids being opened: true when the child should see the screen again. */
    fun shouldAsk(context: Context): Boolean {
        if (check(context, "opened")) return false
        val settings = EntryPointAccessors.fromApplication(context.applicationContext, WorkerEntryPoint::class.java).agentSettings()
        return settings.isPairedSync() && !LockState.isActive(context) &&
            SetupCompletionStore.isCompletedForDevice(context, settings.deviceIdSync())
    }
}
