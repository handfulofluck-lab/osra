package com.familyshield.agent.sos

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import androidx.core.app.NotificationCompat
import com.familyshield.agent.R

/**
 * While the countdown runs outside its screen: a notification with "Cancel", so that a press by mistake can still be
 * stopped. Somebody else may be looking at the phone, so it doesn't mention an SOS, makes no sound, and isn't shown on
 * the locked screen.
 */
internal object SosCountdownNotice {

    private const val TAG = "SosCountdownNotice"
    private const val CHANNEL = "countdown"
    private const val NOTIFICATION_ID = 7303
    private const val EXTRA_KEY = "key"

    fun show(context: Context, dedupeKey: String?) {
        if (dedupeKey == null) return
        runCatching { notify(context.applicationContext, dedupeKey) }
            .onFailure { Log.w(TAG, "countdown notice could not be shown (${it.javaClass.simpleName})") }
    }

    fun remove(context: Context) {
        runCatching { context.getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION_ID) }
    }

    private fun notify(context: Context, dedupeKey: String) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, context.getString(R.string.app_name), NotificationManager.IMPORTANCE_HIGH).apply {
                setSound(null, null)
                enableVibration(false)
            },
        )
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val open = PendingIntent.getActivity(
            context, NOTIFICATION_ID,
            Intent(context, SosActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra(SosActivity.EXTRA_REOPEN, true),
            flags,
        )
        val cancel = PendingIntent.getBroadcast(
            context, NOTIFICATION_ID,
            Intent(context, CancelReceiver::class.java).putExtra(EXTRA_KEY, dedupeKey), flags,
        )
        manager.notify(
            NOTIFICATION_ID,
            NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle(context.getString(R.string.app_name))
                .setContentText(context.getString(R.string.sos_countdown_notice))
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setVisibility(NotificationCompat.VISIBILITY_SECRET)
                .setOngoing(true)
                .setTimeoutAfter(SosStateMachine.DEFAULT_COUNTDOWN_MS)
                .setContentIntent(open)
                .addAction(0, context.getString(R.string.sos_cancel), cancel)
                .build(),
        )
    }

    class CancelReceiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            remove(context)
            SosCountdown.cancelFromNotice(context, intent.getStringExtra(EXTRA_KEY))
        }
    }
}
