package com.familyshield.agent.receivers

import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.familyshield.agent.monitoring.MonitoringNoticeWatch

/**
 * osra-security#219: Android tells an app when its notifications or one of its channels are blocked or allowed again,
 * and the notice tells us when it was swiped away. Not exported: only the system and OSRA Kids itself can reach it.
 */
class MonitoringNoticeReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action !in ACTIONS) return
        runCatching { MonitoringNoticeWatch.check(context, intent.action.orEmpty()) }
            .onFailure { Log.e("MonitoringNotice", "check failed", it) }
    }

    companion object {
        const val ACTION_DISMISSED = "com.familyshield.agent.MONITORING_NOTICE_DISMISSED"

        val ACTIONS = setOf(
            NotificationManager.ACTION_APP_BLOCK_STATE_CHANGED,
            NotificationManager.ACTION_NOTIFICATION_CHANNEL_BLOCK_STATE_CHANGED,
            ACTION_DISMISSED,
        )
    }
}
