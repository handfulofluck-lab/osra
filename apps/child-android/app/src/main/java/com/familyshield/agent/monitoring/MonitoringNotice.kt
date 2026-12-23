package com.familyshield.agent.monitoring

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.familyshield.agent.R
import com.familyshield.agent.receivers.MonitoringNoticeReceiver

/**
 * osra-security#219: the ongoing notice that says OSRA Kids is working. It belongs to no single feature, so it stays
 * when location or the web filter is off.
 */
object MonitoringNotice {

    const val CHANNEL = "osra_monitoring"
    const val NOTIFICATION_ID = 7340

    private fun manager(context: Context): NotificationManager? = context.getSystemService(NotificationManager::class.java)

    private fun createChannel(context: Context) {
        manager(context)?.createNotificationChannel(
            NotificationChannel(CHANNEL, context.getString(R.string.app_name), NotificationManager.IMPORTANCE_LOW)
                .apply {
                    setShowBadge(false)
                    description = pageDescription(context)
                },
        )
    }

    /** What Android prints on the channel's own page. The settings guard knows the page by it, so it must be ours alone. */
    fun pageDescription(context: Context): String = context.getString(R.string.c05_grant_notifications_why)

    /** The names Android lists on OSRA's notification page, for the settings guard. */
    fun channelNames(context: Context): List<String> =
        runCatching { manager(context)?.notificationChannels?.mapNotNull { it.name?.toString() } }.getOrNull().orEmpty()

    /** Asks Android now, never a stored answer. */
    fun canShow(context: Context): Boolean = MonitoringNoticePolicy.canShow(
        appNotificationsOn = runCatching { manager(context)?.areNotificationsEnabled() }.getOrNull(),
        channelImportance = runCatching {
            createChannel(context)
            manager(context)?.getNotificationChannel(CHANNEL)?.importance
        }.getOrNull(),
    )

    fun show(context: Context) {
        runCatching {
            createChannel(context)
            val open = context.packageManager.getLaunchIntentForPackage(context.packageName)?.let {
                PendingIntent.getActivity(context, NOTIFICATION_ID, it, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            }
            // Android 14 lets an ongoing notice be swiped away; the receiver puts it back.
            val dismissed = PendingIntent.getBroadcast(
                context,
                NOTIFICATION_ID,
                Intent(context, MonitoringNoticeReceiver::class.java).setAction(MonitoringNoticeReceiver.ACTION_DISMISSED),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            manager(context)?.notify(
                NOTIFICATION_ID,
                NotificationCompat.Builder(context, CHANNEL)
                    .setSmallIcon(R.drawable.ic_stat_osra)
                    .setContentTitle(context.getString(R.string.app_name))
                    .setContentText(context.getString(R.string.monitoring_notice_text))
                    .setContentIntent(open)
                    .setDeleteIntent(dismissed)
                    .setOngoing(true)
                    .setOnlyAlertOnce(true)
                    .setSilent(true)
                    .setCategory(NotificationCompat.CATEGORY_SERVICE)
                    .build(),
            )
        }
    }

    fun cancel(context: Context) {
        runCatching { manager(context)?.cancel(NOTIFICATION_ID) }
    }

    fun ask(context: Context): MonitoringNoticePolicy.Ask = MonitoringNoticePolicy.ask(
        sdkInt = Build.VERSION.SDK_INT,
        permissionGranted = Build.VERSION.SDK_INT < 33 ||
            ContextCompat.checkSelfPermission(context, android.Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED,
        appNotificationsOn = runCatching { manager(context)?.areNotificationsEnabled() }.getOrNull() == true,
    )

    /** OSRA's own notification page, or its channel page when only the channel is blocked. */
    fun settingsIntent(context: Context): Intent =
        if (ask(context) == MonitoringNoticePolicy.Ask.CHANNEL_SETTINGS) {
            Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                .putExtra(Settings.EXTRA_CHANNEL_ID, CHANNEL)
        } else {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
        }
}
