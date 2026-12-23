package com.familyshield.agent.setup

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.os.Build
import androidx.core.app.NotificationCompat
import com.familyshield.agent.R

/**
 * #1374: on a phone that was paired before the notice existed, one notification after the update that opens it.
 * Location and Chat Check wait until then. Without notification permission nothing shows here; Child home still opens
 * the notice, and the Parent app lists it as a setup step. The words are the Child home row's.
 */
object ChildNoticeReminder {

    const val CHANNEL = "osra_child_notice"
    const val NOTIFICATION_ID = 7374

    fun showIfWaiting(context: Context, teen: Boolean) {
        if (!ChildNoticeStore.isWaiting(context)) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, context.getString(R.string.app_name), NotificationManager.IMPORTANCE_DEFAULT),
            )
        }
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(context.getString(R.string.child_notice_title))
            .setContentText(context.getString(R.string.child_notice_subtitle))
            .setAutoCancel(true)
            .setContentIntent(
                PendingIntent.getActivity(
                    context,
                    NOTIFICATION_ID,
                    ChildNoticeActivity.intent(context, teen),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
            .build()
        runCatching { manager.notify(NOTIFICATION_ID, notification) }
    }

    fun cancel(context: Context) {
        runCatching { context.getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION_ID) }
    }
}
