package com.familyshield.agent.update

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import com.familyshield.agent.R

internal object FullUpdateNotice {
    private const val CHANNEL = "full_update"
    private const val NOTICE = 1425

    fun isAvailable(context: Context): Boolean =
        isAvailable(context.getSystemService(NotificationManager::class.java))

    private fun isAvailable(manager: NotificationManager): Boolean =
        FullUpdateRetryPolicy.canPostNotice(
            appEnabled = manager.areNotificationsEnabled(),
            channelBlocked = manager.getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE,
        )

    fun show(
        context: Context,
        action: Intent,
        text: Int,
        titleRes: Int = R.string.full_update_channel,
    ): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, context.getString(R.string.full_update_channel), NotificationManager.IMPORTANCE_DEFAULT)
        )
        if (!isAvailable(manager)) return false
        val tap = PendingIntent.getActivity(
            context, NOTICE, action, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val message = context.getString(text)
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setContentTitle(context.getString(titleRes))
            .setContentText(message)
            .setStyle(NotificationCompat.BigTextStyle().bigText(message))
            .setContentIntent(tap)
            .setOnlyAlertOnce(true)
            .setAutoCancel(true)
            .build()
        manager.notify(NOTICE, notification)
        return true
    }

    fun cancel(context: Context) {
        context.getSystemService(NotificationManager::class.java).cancel(NOTICE)
    }
}
