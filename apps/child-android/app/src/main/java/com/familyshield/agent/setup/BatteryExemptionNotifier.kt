package com.familyshield.agent.setup

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import com.familyshield.agent.R

/**
 * Issue #1636: local notification shown on the child phone when Android drops a previously
 * observed battery exemption (typically after a MIUI update or reboot).
 *
 * Mirrors [com.familyshield.agent.commands.CommandDispatcher.postResetCodeNotification]:
 * - Bureau-approved title/body strings from `values-<locale>/strings.xml` (`7577493035`, `7577618971`,
 *   `7577748061`, and `values-ur`), zero hardcoded text and zero PII.
 * - Tapping opens the existing battery step in [PairingActivity] (not a new screen).
 * - Cleared automatically once Android reports `isIgnoringBatteryOptimizations == true` again or on
 *   unpair (`AgentSettings.clearPairing`).
 */
object BatteryExemptionNotifier {

    const val CHANNEL_ID = "osra_battery_exemption"
    const val NOTIFICATION_ID = 41636

    fun post(context: Context) {
        runCatching {
            val nm = context.getSystemService(NotificationManager::class.java) ?: return@runCatching
            nm.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    context.getString(R.string.battery_drop_notice_title),
                    NotificationManager.IMPORTANCE_HIGH,
                ),
            )
            val openBatteryStep = PendingIntent.getActivity(
                context,
                NOTIFICATION_ID,
                Intent(context, PairingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                    .putExtra(PairingActivity.EXTRA_OPEN_BATTERY_STEP, true),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val title = context.getString(R.string.battery_drop_notice_title)
            val body = context.getString(R.string.battery_drop_notice_body)
            val notification = NotificationCompat.Builder(context, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_REMINDER)
                .setContentIntent(openBatteryStep)
                .setAutoCancel(true)
                .setOnlyAlertOnce(true)
                .build()
            nm.notify(NOTIFICATION_ID, notification)
        }
    }

    fun cancel(context: Context) {
        runCatching { NotificationManagerCompat.from(context).cancel(NOTIFICATION_ID) }
    }
}
