package com.familyshield.agent.setup

import android.content.Context
import java.time.LocalDate

/**
 * #442: whether this phone may send the list of installed apps and the screen time to OSRA's servers. Google asks for
 * an explanation and a yes before either leaves the phone, so everything that is not a yes means "not sent":
 * undecided (a new phone, or one that was paired before this build) and "Not now" alike.
 *
 * It is a switch on this phone, not a consent on record: a parent often sets up the phone, so a tap says nothing about
 * who made it (Karim, 23 Dec). It belongs to the pairing and goes with it ([clear]).
 *
 * Only sending stops. The rules that work on the phone (limits, bedtime, blocked apps) and their own alerts go on.
 */
object AppInfoSharing {
    enum class Choice { UNDECIDED, AGREED, DECLINED }

    /**
     * Karim, 24 Dec: setup does not finish without Agree, so no family is without the list. Google may object to a
     * choice that is not really free; `false` here lets setup finish after Not now, and then the closing words of the
     * disclosure and the data safety form change too. A phone that finished setup earlier keeps its protection either way.
     */
    private const val SETUP_NEEDS_AGREEMENT = true

    fun setupMayFinishWithout(choice: Choice): Boolean = !SETUP_NEEDS_AGREEMENT && choice == Choice.DECLINED

    private const val PREFS = "osra_app_info_sharing"
    private const val KEY_CHOICE = "choice"
    private const val KEY_AGREED_AT = "agreed_at_ms"
    private const val KEY_BASELINE_DAY = "baseline_day"
    private const val KEY_BASELINE_MINUTES = "baseline_minutes"

    fun choice(context: Context): Choice = fromName(prefs(context).getString(KEY_CHOICE, null))

    fun isShared(context: Context): Boolean = choice(context) == Choice.AGREED

    /** Anything unreadable is undecided, so it is asked again and nothing is sent meanwhile. */
    fun fromName(name: String?): Choice = Choice.values().firstOrNull { it.name == name } ?: Choice.UNDECIDED

    /** [minutesToday] is what the phone has counted so far today; it is never sent (see [minutesToSend]). */
    fun agree(context: Context, minutesToday: Int, nowMs: Long = System.currentTimeMillis()) {
        if (isShared(context)) return // a second Agree must not move the start
        prefs(context).edit()
            .putString(KEY_CHOICE, Choice.AGREED.name)
            .putLong(KEY_AGREED_AT, nowMs)
            .putString(KEY_BASELINE_DAY, LocalDate.now().toString())
            .putInt(KEY_BASELINE_MINUTES, minutesToday)
            .commit()
    }

    fun decline(context: Context) {
        prefs(context).edit().clear().putString(KEY_CHOICE, Choice.DECLINED.name).commit()
    }

    /** Usage before this moment is never sent. */
    fun agreedAtMs(context: Context): Long = prefs(context).getLong(KEY_AGREED_AT, 0L)

    /** Today's minutes for the live view, without the part from before Agree. */
    fun liveMinutes(context: Context, totalToday: Int): Int = minutesToSend(
        totalToday = totalToday,
        today = LocalDate.now().toString(),
        baselineDay = prefs(context).getString(KEY_BASELINE_DAY, null),
        baselineMinutes = prefs(context).getInt(KEY_BASELINE_MINUTES, 0),
    )

    fun minutesToSend(totalToday: Int, today: String, baselineDay: String?, baselineMinutes: Int): Int =
        if (today == baselineDay) (totalToday - baselineMinutes).coerceAtLeast(0) else totalToday

    fun clear(context: Context) {
        prefs(context).edit().clear().commit()
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
