package com.familyshield.agent.sos

import android.app.KeyguardManager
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
 * stopped. Somebody else may be looking at the phone, so it doesn't mention an SOS, makes no sound, stays in the panel,
 * and isn't shown on the locked screen.
 */
internal object SosCountdownNotice {

    private const val TAG = "SosCountdownNotice"
    private const val CHANNEL = "countdown"
    internal const val NOTIFICATION_ID = 7303
    private const val EXTRA_KEY = "key"

    /** Shown for as long as the countdown still runs, [remainingMs], and not a moment longer. */
    fun show(context: Context, dedupeKey: String?, remainingMs: Long) {
        if (dedupeKey == null || remainingMs <= 0L) return
        runCatching { notify(context.applicationContext, dedupeKey, remainingMs) }
            .onFailure { Log.w(TAG, "countdown notice could not be shown (${it.javaClass.simpleName})") }
    }

    fun remove(context: Context) {
        runCatching { context.getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION_ID) }
    }

    private fun notify(context: Context, dedupeKey: String, remainingMs: Long) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(
            // Not higher: Android would show it at the top of the screen, to whoever stands next to the child.
            NotificationChannel(CHANNEL, context.getString(R.string.app_name), NotificationManager.IMPORTANCE_DEFAULT).apply {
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
            Intent(context, CancelReceiver::class.java).putExtra(EXTRA_KEY, dedupeKey)
                .addFlags(Intent.FLAG_RECEIVER_FOREGROUND), // Seconds count: not behind the background broadcasts.
            flags,
        )
        manager.notify(
            NOTIFICATION_ID,
            NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle(context.getString(R.string.app_name))
                .setContentText(context.getString(R.string.sos_countdown_notice))
                .setPriority(NotificationCompat.PRIORITY_DEFAULT)
                .setVisibility(NotificationCompat.VISIBILITY_SECRET)
                .setOngoing(true)
                .setTimeoutAfter(remainingMs)
                .setContentIntent(open)
                .addAction(
                    NotificationCompat.Action.Builder(0, context.getString(R.string.sos_cancel), cancel)
                        .setAuthenticationRequired(true).build(),
                )
                .build(),
        )
    }

    class CancelReceiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            // Only on the unlocked phone: whoever holds a locked one can't stop it.
            if (context.getSystemService(KeyguardManager::class.java)?.isKeyguardLocked != false) return
            Log.i(TAG, "cancelled from the notice")
            remove(context)
            val pending = goAsync()
            SosCountdown.cancelFromNotice(context, intent.getStringExtra(EXTRA_KEY)) { pending.finish() }
        }
    }
}
