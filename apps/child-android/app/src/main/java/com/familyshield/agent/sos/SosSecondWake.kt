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
import com.familyshield.agent.telemetry.BootClock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * A second wake-up for an SOS whose app was closed right after the tap.
 *
 * Every link of [SosRetryWorker] is a timed job, and Android may start timed jobs later than asked. This alarm is
 * independent of them. There is one per tap and it needs no permission. While the SOS is fresh
 * ([SosDeliveryPolicy.PERSISTENT_FRESH_WINDOW_MS]), each failed attempt moves it to the next one. It sends nothing
 * itself: when the timed job has not run by then, it hands the stored record of this one tap to the queue again, with
 * the same dedupe key, and [SosRetryWorker] asks [SosPairingPolicy] as for every other attempt.
 */
internal object SosSecondWake {
    const val ACTION = "com.familyshield.agent.sos.SECOND_WAKE"
    private const val TAG = "SosSecondWake"

    /** The alarm goes off this long before the timed job is due, and that job gets [JOB_HEAD_START_MS] to run first. */
    private const val BEFORE_THE_JOB_MS = 500L

    /**
     * For the first attempt, 10 s after the tap. Android delivers an ordinary alarm on time only when it is set less
     * than 10 s ahead. A longer one may come later by up to three quarters of its time: 45 s for the longest gap here.
     */
    internal const val ALARM_AFTER_MS = SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS - BEFORE_THE_JOB_MS

    internal const val JOB_HEAD_START_MS = 3_000L

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** Arming the same tap again moves its one alarm. */
    fun arm(context: Context, dedupeKey: String, afterMs: Long = ALARM_AFTER_MS) {
        runCatching {
            val alarm = context.getSystemService(AlarmManager::class.java) ?: return
            val wake = pendingIntent(context, dedupeKey, PendingIntent.FLAG_UPDATE_CURRENT) ?: return
            alarm.set(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + afterMs, wake)
        }.onFailure { Log.w(TAG, "sos second wake could not be set (${it.javaClass.simpleName})") }
    }

    /**
     * Moves the alarm of a waiting SOS to its next attempt, [delayMs] from now. An older SOS keeps only its timed jobs.
     * The SOS may end at the same moment, so the record is read after the alarm is set: [end] comes after its removal.
     */
    fun moveToNext(context: Context, queued: SosAlertCodec.Queued, delayMs: Long, nowMs: Long = System.currentTimeMillis()) {
        val key = queued.alert.dedupeKey ?: return
        val ageMs = queued.ageMs(nowMs, SystemClock.elapsedRealtime(), BootClock.bootCountNow(context))
        if (ageMs >= SosDeliveryPolicy.PERSISTENT_FRESH_WINDOW_MS) return
        arm(context, key, delayMs - BEFORE_THE_JOB_MS)
        val waiting = runCatching { SosPendingStore.pending(context).any { it.alert.dedupeKey == key } }.getOrDefault(true)
        if (!waiting) end(context, key)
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
        val before = record() ?: return
        wait(JOB_HEAD_START_MS)
        val queued = record() ?: return
        if (queued.retryIndex != before.retryIndex) return // The timed job ran and moved the alarm to the next attempt.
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
