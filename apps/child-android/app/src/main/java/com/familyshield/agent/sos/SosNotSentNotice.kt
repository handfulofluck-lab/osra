package com.familyshield.agent.sos

import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.util.Log
import androidx.core.app.NotificationCompat
import com.familyshield.agent.R
import com.familyshield.agent.commands.CommandDispatcher
import com.familyshield.agent.sos.SosDeliveryProgress.Status

/**
 * #2030: tells the child that an SOS can no longer be sent when the SOS screen is not open any more.
 *
 * The person the child fears may be holding the phone, so the notification never mentions an SOS: it only asks to open
 * the app. Android hides a private notification on the locked screen only when the owner chose that in the settings, so
 * hiding the words there cannot be left to Android. [SosNotSentActivity] shows them, and only on an unlocked phone.
 */
internal object SosNotSentNotice {

    private const val TAG = "SosNotSentNotice"
    private const val PREFS = "osra_sos_not_sent"
    private const val KEY_STATUS = "status"
    private const val NOTIFICATION_ID = 7302

    /** [status] is [Status.EXPIRED] or [Status.FAILED]. It stays until the child has seen the words. */
    fun show(context: Context, status: Status) {
        save(prefs(context), status)
        runCatching { notify(context, status) }
            .onFailure { Log.w(TAG, "sos notice could not be shown (${it.javaClass.simpleName})") }
    }

    /** For a child who opens the app without the notification, or whose phone does not allow notifications. */
    fun openIfWaiting(activity: Activity) {
        waiting(prefs(activity))?.let { activity.startActivity(SosNotSentActivity.intent(activity, it)) }
    }

    /** The child has seen the words, or has pressed SOS again. */
    fun clear(context: Context) {
        prefs(context).edit().clear().apply()
        runCatching { context.getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION_ID) }
    }

    internal fun save(prefs: SharedPreferences, status: Status) {
        prefs.edit().putString(KEY_STATUS, status.name).commit()
    }

    internal fun waiting(prefs: SharedPreferences): Status? =
        prefs.getString(KEY_STATUS, null)?.let { name -> Status.entries.firstOrNull { it.name == name && it.notSent } }

    private fun notify(context: Context, status: Status) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(
            NotificationChannel(
                CommandDispatcher.CHANNEL_COMMANDS,
                context.getString(R.string.notification_channel_commands),
                NotificationManager.IMPORTANCE_HIGH,
            ),
        )
        val open = PendingIntent.getActivity(
            context, NOTIFICATION_ID,
            SosNotSentActivity.intent(context, status).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(context, CommandDispatcher.CHANNEL_COMMANDS)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(context.getString(R.string.app_name))
            .setContentText(context.getString(R.string.sos_not_sent_open_app))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setOnlyAlertOnce(true)
            .setAutoCancel(true)
            .setContentIntent(open)
            .build()
        manager.notify(NOTIFICATION_ID, notification)
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
