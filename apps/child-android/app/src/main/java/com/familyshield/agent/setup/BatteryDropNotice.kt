package com.familyshield.agent.setup

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.os.Build
import androidx.core.app.NotificationCompat
import com.familyshield.agent.R

/**
 * Issue #1636 (notice row): tells the child phone that Android stopped exempting OSRA from battery limits,
 * which MIUI does after an update or a restart (Ahmed, #1085), and leads back into the app.
 *
 * Shown only for a fresh [BatteryExemptionVerdict.DROPPED] (see [BatteryExemptionWatch.showsNotice]) and
 * withdrawn when Android reports the exemption again. The tap opens OSRA's own launcher entry with no extras:
 * after #1661 a paired phone lands on Child Home, where the battery step sits behind the parent PIN like every
 * other setup step. The notice carries no route of its own into setup (osra-security#138).
 *
 * The channel is named with the app's own name so this row adds no text beyond the two Bureau strings.
 */
object BatteryDropNotice {

    const val CHANNEL = "osra_battery_drop"
    const val NOTIFICATION_ID = 7336

    fun show(context: Context) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, context.getString(R.string.app_name), NotificationManager.IMPORTANCE_DEFAULT),
            )
        }
        val body = context.getString(R.string.battery_drop_notice_body)
        val builder = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(context.getString(R.string.battery_drop_notice_title))
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setAutoCancel(true)
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
        if (launch != null) {
            builder.setContentIntent(
                PendingIntent.getActivity(
                    context,
                    NOTIFICATION_ID,
                    launch,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
        }
        runCatching { manager.notify(NOTIFICATION_ID, builder.build()) }
    }

    fun cancel(context: Context) {
        runCatching { context.getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION_ID) }
    }
}
