package com.familyshield.agent.sos

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.SystemClock
import android.util.Log
import androidx.work.WorkManager
import com.familyshield.agent.recovery.ServiceRevivalReceiver
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * A second wake-up for an SOS whose app was closed right after the tap.
 *
 * The first link of [SosRetryWorker] is a timed job, and Android may start timed jobs later than asked. This alarm is
 * independent of them. It is set once per tap and needs no permission. It sends nothing itself: when the timed job has
 * not finished the SOS by then, it hands the stored record of this one tap to the queue again, with the same dedupe
 * key, and [SosRetryWorker] asks [SosPairingPolicy] as for every other attempt.
 */
internal object SosSecondWake {
    const val ACTION = "com.familyshield.agent.sos.SECOND_WAKE"
    private const val TAG = "SosSecondWake"

    /** Android delivers an ordinary alarm on time only when it is set less than 10 s ahead; it widens longer ones. */
    internal const val ALARM_AFTER_MS = 9_500L

    /** The timed job is due at [SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS]: it gets this long after the alarm to finish. */
    internal const val JOB_HEAD_START_MS = 3_000L

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** Arming the same tap again moves its one alarm. */
    fun arm(context: Context, dedupeKey: String) {
        runCatching {
            val alarm = context.getSystemService(AlarmManager::class.java) ?: return
            val wake = pendingIntent(context, dedupeKey, PendingIntent.FLAG_UPDATE_CURRENT) ?: return
            alarm.set(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + ALARM_AFTER_MS, wake)
        }.onFailure { Log.w(TAG, "sos second wake could not be set (${it.javaClass.simpleName})") }
    }

    /** Call after the stored record is gone, so an alarm that fires in between finds nothing to send. */
    fun end(context: Context, dedupeKey: String) {
        runCatching {
            val wake = pendingIntent(context, dedupeKey, PendingIntent.FLAG_NO_CREATE) ?: return
            context.getSystemService(AlarmManager::class.java)?.cancel(wake)
            wake.cancel()
        }.onFailure { Log.w(TAG, "sos second wake could not be ended (${it.javaClass.simpleName})") }
    }

    /** Called by [ServiceRevivalReceiver], which Android starts even when the app was closed. */
    fun onAlarm(context: Context, intent: Intent, result: BroadcastReceiver.PendingResult?) {
        val app = context.applicationContext
        val key = intent.data?.schemeSpecificPart
        scope.launch {
            try {
                if (key != null) {
                    wake(
                        key = key,
                        stored = { SosPendingStore.pending(app) },
                        send = { SosRetryWorker.enqueueReconnect(app, it) },
                        withdraw = { WorkManager.getInstance(app).cancelAllWorkByTag(SosRetryWorker.tagFor(key)) },
                    )
                }
            } catch (err: Exception) {
                Log.w(TAG, "sos second wake failed (${err.javaClass.simpleName})")
            } finally {
                result?.finish()
            }
        }
    }

    /** Only the tap this alarm was set for: another one may still be in its countdown. */
    internal suspend fun wake(
        key: String,
        stored: () -> List<SosAlertCodec.Queued>,
        send: suspend (SosAlertCodec.Queued) -> Unit,
        withdraw: () -> Unit,
        wait: suspend (Long) -> Unit = { delay(it) },
    ) {
        fun record() = stored().firstOrNull { it.alert.dedupeKey == key }
        if (record() == null) return
        wait(JOB_HEAD_START_MS)
        val queued = record() ?: return
        Log.i(TAG, "sos still waiting; second wake hands it to the queue")
        send(queued)
        if (record() == null) withdraw() // It ended while it was handed over.
    }

    private fun pendingIntent(context: Context, dedupeKey: String, flag: Int): PendingIntent? = PendingIntent.getBroadcast(
        context,
        0,
        Intent(context, ServiceRevivalReceiver::class.java).setAction(ACTION)
            .setData(Uri.fromParts("sos", dedupeKey, null)), // The data tells two alarms apart, an extra would not.
        flag or PendingIntent.FLAG_IMMUTABLE,
    )
}
