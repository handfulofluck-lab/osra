package com.familyshield.agent.setup

import android.content.Context
import java.time.LocalDate

/**
 * #442: whether this phone may send the list of installed apps and the screen time to OSRA's servers. Google asks for
 * an explanation and a yes before either leaves the phone, so everything that is not a yes means "not sent":
 * undecided (a new phone, or one that was paired before this build) and "Not now" alike.
 *
 * It is a switch on this phone, not a consent on record: a parent often sets up the phone, so a tap says nothing about
 * who made it (Karim, 23 Dec). It belongs to one pairing: it goes with the removal ([clear]), and a new pairing takes
 * over only an answer given in its own setup ([takeOverForPairing]), also when the old pairing was lost without a removal.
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
    /** Set while the answer waits for the pairing of the setup it was given in. */
    private const val KEY_BEFORE_PAIRING = "before_pairing"
    private const val KEY_BASELINE_DAY = "baseline_day"
    private const val KEY_BASELINE_MINUTES = "baseline_minutes"

    fun choice(context: Context): Choice = fromName(prefs(context).getString(KEY_CHOICE, null))

    fun isShared(context: Context): Boolean = choice(context) == Choice.AGREED

    /** Anything unreadable is undecided, so it is asked again and nothing is sent meanwhile. */
    fun fromName(name: String?): Choice = Choice.values().firstOrNull { it.name == name } ?: Choice.UNDECIDED

    /**
     * [minutesToday] is what the phone has counted so far today; it is never sent (see [minutesToSend]).
     * [beforePairing]: the phone is known to have no pairing now, so the answer is meant for the next one.
     */
    fun agree(
        context: Context,
        minutesToday: Int,
        beforePairing: Boolean = false,
        nowMs: Long = System.currentTimeMillis(),
    ) {
        // A second Agree must not move the start. One in a new setup counts anew: the yes that is there is an old one.
        if (isShared(context) && (!beforePairing || isBeforePairing(context))) return
        prefs(context).edit()
            .putBoolean(KEY_BEFORE_PAIRING, beforePairing)
            .putString(KEY_CHOICE, Choice.AGREED.name)
            .putLong(KEY_AGREED_AT, nowMs)
            .putString(KEY_BASELINE_DAY, LocalDate.now().toString())
            .putInt(KEY_BASELINE_MINUTES, minutesToday)
            .commit()
    }

    fun decline(context: Context, beforePairing: Boolean = false) {
        prefs(context).edit().clear()
            .putString(KEY_CHOICE, Choice.DECLINED.name)
            .putBoolean(KEY_BEFORE_PAIRING, beforePairing)
            .commit()
    }

    /**
     * Called before a new pairing is stored, so nothing can be sent to it under an older answer. Keeps the answer of this
     * setup and uses it up; drops every other one, and setup asks again. False when that could not be written: then the
     * phone must not pair. If the app dies before the pairing is stored, the answer counts as used and is asked again.
     */
    fun takeOverForPairing(context: Context): Boolean {
        val edit = prefs(context).edit()
        return (if (isBeforePairing(context)) edit.remove(KEY_BEFORE_PAIRING) else edit.clear()).commit()
    }

    /**
     * Only after [takeOverForPairing] succeeded, so what is left was given in this setup. No credentials were stored, so
     * there is surely no pairing: the answer waits for the next try.
     */
    fun pairingNotStored(context: Context) {
        if (choice(context) != Choice.UNDECIDED) prefs(context).edit().putBoolean(KEY_BEFORE_PAIRING, true).commit()
    }

    /** False when the question was opened on a paired phone and that pairing is gone: the answer was for the old family. */
    fun answerCounts(openedWithoutPairing: Boolean, noPairingNow: Boolean): Boolean = openedWithoutPairing || !noPairingNow

    private fun isBeforePairing(context: Context): Boolean = prefs(context).getBoolean(KEY_BEFORE_PAIRING, false)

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
