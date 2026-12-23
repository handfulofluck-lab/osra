package com.familyshield.agent.monitoring

/**
 * osra-security#219: whether OSRA Kids can show its own ongoing notice, and what a change means. Pure, so every rule
 * is a JVM row; [MonitoringNotice] asks Android and [MonitoringNoticeWatch] acts.
 */
object MonitoringNoticePolicy {

    /** `NotificationManager.IMPORTANCE_NONE`: the channel is blocked. */
    const val IMPORTANCE_NONE = 0

    /**
     * Null means the state could not be read. That counts as "cannot be shown": a notice nobody can confirm is not a
     * visible one (Ahmed's ruling, osra-security#219).
     */
    fun canShow(appNotificationsOn: Boolean?, channelImportance: Int?): Boolean =
        appNotificationsOn == true && channelImportance != null && channelImportance != IMPORTANCE_NONE

    /** One loss, from the moment it was seen until the notice can be shown again. Zero means "not off". */
    data class Record(val offSinceMs: Long = 0L, val alertedForMs: Long = 0L)

    data class Step(val record: Record, val changed: Boolean, val tellParentAndChild: Boolean)

    /**
     * [setupComplete] holds the alert and the child's screen back while setup still has its own step open. The start
     * time is kept from the first sight of the loss, so an offline or restarted phone reports the real one.
     */
    fun next(record: Record, canShow: Boolean, setupComplete: Boolean, nowMs: Long): Step {
        if (canShow) return Step(Record(), changed = record.offSinceMs != 0L, tellParentAndChild = false)
        val since = if (record.offSinceMs != 0L) record.offSinceMs else nowMs
        val tell = setupComplete && record.alertedForMs != since
        return Step(
            record = Record(since, if (tell) since else record.alertedForMs),
            changed = record.offSinceMs == 0L,
            tellParentAndChild = tell,
        )
    }

    enum class Ask { SYSTEM_PROMPT, APP_SETTINGS, CHANNEL_SETTINGS }

    /** Where "Allow notifications" leads. Below Android 13 there is no prompt, only the settings page. */
    fun ask(sdkInt: Int, permissionGranted: Boolean, appNotificationsOn: Boolean): Ask = when {
        sdkInt >= 33 && !permissionGranted -> Ask.SYSTEM_PROMPT
        !appNotificationsOn -> Ask.APP_SETTINGS
        else -> Ask.CHANNEL_SETTINGS
    }

    /** Android answers "no" without showing anything once it stops asking; then only the settings page helps. */
    fun openSettingsAfterPrompt(granted: Boolean, rationaleBefore: Boolean, rationaleAfter: Boolean): Boolean =
        !granted && !rationaleBefore && !rationaleAfter
}

/**
 * The one place that decides which checks stop while the notice cannot be shown.
 *
 * **Open decision (Karim, osra-security#219).** The set is empty until then, so nothing stops. Limits, blocks, bedtime,
 * lock, SOS and urgent help are not in [Check] at all: they never pause.
 */
object MonitoringPausePolicy {

    enum class Check { CHAT_TEXT, SEARCHES, LOCATION }

    val PAUSED_WITHOUT_NOTICE: Set<Check> = emptySet()

    fun isPaused(
        check: Check,
        noticeVisible: Boolean,
        playBuild: Boolean,
        paused: Set<Check> = PAUSED_WITHOUT_NOTICE,
    ): Boolean = playBuild && !noticeVisible && check in paused
}
