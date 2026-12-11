package com.familyshield.agent.enforcement

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import com.familyshield.agent.R
import com.familyshield.agent.commands.CommandDispatcher
import com.familyshield.agent.network.dto.RequestDecisionDto
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.telemetry.EnforcementScreenTracker
import com.familyshield.agent.ui.home.ChildHomePolicy
import org.json.JSONArray
import org.json.JSONObject

/**
 * Durable SharedPreferences store for [TimeRequestNoticePolicy] (#1710).
 *
 * Separate from [com.familyshield.agent.ui.home.ChildHomeStore] and [com.familyshield.agent.ui.request.AskParentActivity]'s
 * pending-spinner prefs so clearing the UI waiting state on `bonus_time` / `rules_updated` never
 * drops the matched decision notice before `RuleRepository.refresh()` delivers `recentRequestDecisions`.
 */
object TimeRequestNoticeStore {

    private const val PREFS_NAME = "osra_time_request_notice_v1"
    private const val KEY_TRACKED = "tracked_requests"
    private const val KEY_ANNOUNCED = "announced_keys"
    private const val MAX_TRACKED_REQUESTS = 10

    private val lock = Any()

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun recordRequestSent(
        context: Context,
        requestId: String?,
        sentAtMs: Long,
        seenDecisionKeys: Set<String>,
    ) = synchronized(lock) {
        val current = loadTrackedLocked(context)
            .filter { it.sentAtMs > 0L && (sentAtMs - it.sentAtMs) <= TimeRequestNoticePolicy.TRACKING_WINDOW_MS }
            .toMutableList()
        val normalizedId = requestId?.trim()?.takeIf { it.isNotEmpty() }
        if (normalizedId != null) {
            current.removeAll { it.requestId == normalizedId }
        }
        current.add(
            TrackedTimeRequest(
                requestId = normalizedId,
                sentAtMs = sentAtMs,
                seenDecisionKeys = seenDecisionKeys,
            ),
        )
        saveStateLocked(
            context = context,
            tracked = current.takeLast(MAX_TRACKED_REQUESTS),
            announced = loadAnnouncedLocked(context),
        )
    }

    /**
     * Marks a request (and any matching server decision keys) as already shown live in
     * [com.familyshield.agent.ui.request.AskParentActivity] so closing that screen before the
     * async rules refresh finishes cannot trigger a duplicate system notification.
     */
    fun markHandledInForeground(
        context: Context,
        requestId: String?,
        decisionKeys: Collection<String>,
    ) = synchronized(lock) {
        val normalizedId = requestId?.trim()?.takeIf { it.isNotEmpty() }
        val tracked = loadTrackedLocked(context).toMutableList()
        if (normalizedId != null) {
            tracked.removeAll { it.requestId == normalizedId }
        } else {
            tracked.removeAll { it.requestId == null }
        }
        val announced = LinkedHashSet(loadAnnouncedLocked(context))
        for (key in decisionKeys) {
            if (key.isNotBlank()) announced.add(key)
        }
        val trimmed = if (announced.size > TimeRequestNoticePolicy.MAX_ANNOUNCED_KEYS) {
            announced.toList().takeLast(TimeRequestNoticePolicy.MAX_ANNOUNCED_KEYS).toSet()
        } else {
            announced
        }
        saveStateLocked(context, tracked, trimmed)
    }

    /** Evaluates [decisions], persists the updated de-dup state first, then emits any new notices. */
    fun consumeNewNotices(
        context: Context,
        decisions: List<RequestDecisionDto>,
        askParentInForeground: Boolean,
        nowMs: Long = System.currentTimeMillis(),
    ): List<TimeRequestNotice> = synchronized(lock) {
        val plan = TimeRequestNoticePolicy.selectNewNotices(
            decisions = decisions,
            trackedRequests = loadTrackedLocked(context),
            announcedKeys = loadAnnouncedLocked(context),
            askParentInForeground = askParentInForeground,
            nowMs = nowMs,
        )
        saveStateLocked(context, plan.remainingRequests, plan.announcedKeys)
        plan.notices
    }

    fun clear(context: Context) = synchronized(lock) {
        prefs(context).edit().clear().apply()
    }

    private fun loadTrackedLocked(context: Context): List<TrackedTimeRequest> {
        val raw = prefs(context).getString(KEY_TRACKED, null) ?: return emptyList()
        return runCatching {
            val array = JSONArray(raw)
            buildList {
                for (i in 0 until array.length()) {
                    val obj = array.optJSONObject(i) ?: continue
                    val seenArr = obj.optJSONArray("seen")
                    val seen = buildSet {
                        if (seenArr != null) {
                            for (j in 0 until seenArr.length()) {
                                val s = seenArr.optString(j, "")
                                if (s.isNotBlank()) add(s)
                            }
                        }
                    }
                    add(
                        TrackedTimeRequest(
                            requestId = obj.optString("requestId", "").takeIf { it.isNotBlank() },
                            sentAtMs = obj.optLong("sentAtMs", 0L),
                            seenDecisionKeys = seen,
                        ),
                    )
                }
            }
        }.getOrDefault(emptyList())
    }

    private fun loadAnnouncedLocked(context: Context): Set<String> {
        val raw = prefs(context).getString(KEY_ANNOUNCED, null) ?: return emptySet()
        return runCatching {
            val array = JSONArray(raw)
            LinkedHashSet<String>().apply {
                for (i in 0 until array.length()) {
                    val s = array.optString(i, "")
                    if (s.isNotBlank()) add(s)
                }
            }
        }.getOrDefault(emptySet())
    }

    private fun saveStateLocked(
        context: Context,
        tracked: List<TrackedTimeRequest>,
        announced: Set<String>,
    ) {
        val trackedArr = JSONArray()
        for (req in tracked) {
            val seenArr = JSONArray()
            for (k in req.seenDecisionKeys) seenArr.put(k)
            trackedArr.put(
                JSONObject().apply {
                    if (!req.requestId.isNullOrBlank()) put("requestId", req.requestId)
                    put("sentAtMs", req.sentAtMs)
                    put("seen", seenArr)
                },
            )
        }
        val announcedArr = JSONArray()
        for (k in announced) announcedArr.put(k)
        prefs(context).edit()
            .putString(KEY_TRACKED, trackedArr.toString())
            .putString(KEY_ANNOUNCED, announcedArr.toString())
            .apply()
    }
}

/**
 * Posts one short localized notice on the child phone for each answered "more time" request when
 * [com.familyshield.agent.ui.request.AskParentActivity] is not in front (#1710).
 */
object TimeRequestReplyNotice {

    fun onRulesRefreshed(
        context: Context,
        decisions: List<RequestDecisionDto>,
        nowMs: Long = System.currentTimeMillis(),
    ) {
        val askParentVisible = EnforcementScreenTracker.isScreenVisible("AskParentActivity")
        val notices = TimeRequestNoticeStore.consumeNewNotices(
            context = context,
            decisions = decisions,
            askParentInForeground = askParentVisible,
            nowMs = nowMs,
        )
        for (notice in notices) {
            postNotification(context, notice)
        }
    }

    /** Formats a duration in minutes using the app's existing C-01 duration format (Western digits). */
    fun formatDuration(context: Context, totalMinutes: Int): String {
        val safe = totalMinutes.coerceAtLeast(0)
        val hours = safe / 60
        val mins = safe % 60
        val hoursWestern = ChildHomePolicy.formatWesternInt(hours)
        val minsWestern = ChildHomePolicy.formatWesternInt(mins)
        val res = context.resources
        return when {
            hours > 0 && mins > 0 -> context.getString(
                R.string.c01_hours_and_minutes,
                res.getQuantityString(R.plurals.c01_hours, hours, hoursWestern),
                res.getQuantityString(R.plurals.c01_minutes, mins, minsWestern),
            )
            hours > 0 -> res.getQuantityString(R.plurals.c01_hours, hours, hoursWestern)
            else -> res.getQuantityString(R.plurals.c01_minutes, mins, minsWestern)
        }
    }

    fun formatBody(context: Context, notice: TimeRequestNotice): String? {
        return when (notice.kind) {
            TimeRequestReplyKind.GRANTED -> {
                val mins = notice.grantedMinutes?.takeIf { it > 0 } ?: return null
                context.getString(R.string.time_request_notice_approved, formatDuration(context, mins))
            }
            TimeRequestReplyKind.DECLINED -> context.getString(R.string.time_request_notice_declined)
            TimeRequestReplyKind.WAITING -> null
        }
    }

    fun postNotification(context: Context, notice: TimeRequestNotice) {
        val body = formatBody(context, notice) ?: return
        runCatching {
            val nm = context.getSystemService(NotificationManager::class.java) ?: return
            nm.createNotificationChannel(
                NotificationChannel(
                    CommandDispatcher.CHANNEL_COMMANDS,
                    context.getString(R.string.notification_channel_commands),
                    NotificationManager.IMPORTANCE_HIGH,
                ),
            )
            val tapIntent = Intent(context, PairingActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            val pendingTap = PendingIntent.getActivity(
                context,
                TimeRequestNoticePolicy.notificationIdFor(notice.decisionKey),
                tapIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val notification = NotificationCompat.Builder(context, CommandDispatcher.CHANNEL_COMMANDS)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle(context.getString(R.string.app_name))
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_STATUS)
                .setAutoCancel(true)
                .setContentIntent(pendingTap)
                .build()
            nm.notify(TimeRequestNoticePolicy.notificationIdFor(notice.decisionKey), notification)
        }
    }
}
