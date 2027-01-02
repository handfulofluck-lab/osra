package com.familyshield.agent.data

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.os.SystemClock
import android.util.Log
import com.familyshield.agent.telemetry.BootClock

/** ADR-0094: the limits for everything that waits on this phone until the server has it. Karim's decision, 26 Dec 2026. */
object WaitingData {
    /**
     * Counted from the moment the phone read the item, on the [WaitingClock]; also offline and during a pause. An item
     * goes out while it is younger, and is deleted when it is exactly this old.
     */
    const val MAX_AGE_MS: Long = 7L * 24 * 60 * 60 * 1000

    /** When more messages wait, the oldest one of the chat with the most waiting messages goes. */
    const val MAX_MESSAGES: Int = 2_000

    /** When more searches wait, the oldest goes. */
    const val MAX_SEARCHES: Int = 2_000

    /** When more places wait, the oldest goes (ADR-0094). */
    const val MAX_PINGS: Int = 25_000
}

/**
 * ADR-0094 §3: tells how long an item has waited, whatever happens to the phone's date. It starts at the phone's date and
 * from then on only runs forward, with the clock that also counts while the phone sleeps. That clock starts again with
 * the phone, so the date bridges a restart: the state holds how the two belonged together last, and [now] stores it
 * again when the date was changed ([WaitingClockReceiver] asks at that moment) and every few minutes.
 *
 * Only the distance between two values means anything. Never show or send one.
 */
class WaitingClock internal constructor(
    private val store: SharedPreferences,
    private val elapsedMs: () -> Long,
    private val bootCount: () -> Int?,
    private val wallMs: () -> Long,
) {
    /** The phone can't have been restarted between two readings of one process, whatever its start counter says. */
    private var readBefore = false

    /**
     * The start counter tells whether the phone was restarted since the last reading. Some phones can't always read it.
     * Then, in a new process, the date decides: when it went further than the running clock, that counts as a restart
     * and the larger of the two is taken, because a changed date is stored at once and so rarely is the reason.
     * The price: if the date was changed while the app was force-stopped, what waits gets too old too early. The other
     * way round it would stay longer than the seven days that families are told.
     */
    @Synchronized
    fun now(): Long = read(dateChanged = false)

    /** The phone said that its date was changed: stored however small the change is, or the next restart counts it as time. */
    @Synchronized
    fun onDateChanged() {
        read(dateChanged = true)
    }

    private fun read(dateChanged: Boolean): Long {
        val elapsed = elapsedMs()
        val wall = wallMs()
        val boot = bootCount()
        val sameProcess = readBefore
        readBefore = true
        if (!store.contains(KEY_VALUE)) {
            save(wall, elapsed, wall, boot, sureValue = wall, sureWall = wall)
            return wall
        }
        val ran = elapsed - store.getLong(KEY_ELAPSED, 0)
        val dateWent = wall - store.getLong(KEY_WALL, 0)
        val sureBoot = store.getInt(KEY_SURE_BOOT, NO_BOOT).takeIf { it != NO_BOOT }
        val lastWasSure = store.getBoolean(KEY_SURE, false)
        val sameStart = when {
            sameProcess -> true
            ran < 0 -> false
            boot != null && boot == sureBoot -> true
            boot != null && lastWasSure -> false
            else -> (dateWent - ran <= DATE_MOVED_MS).also { same ->
                Log.w(TAG, "start counter unknown: ${if (same) "same start" else "counted as a restart"}, ${maxOf(ran, dateWent) / HOUR_MS} h")
            }
        }
        val step = if (sameStart) ran else maxOf(elapsed, dateWent)
        var value = store.getLong(KEY_VALUE, 0) + step
        val sureValue = store.getLong(KEY_SURE_VALUE, 0)
        // A change of the date inside one start is no time that passed, so the last sure reading moves with it.
        val sureWall = store.getLong(KEY_SURE_WALL, 0) + if (sameStart) dateWent - ran else 0
        // The counter is back and shows a restart: the whole gap since it was read last counts, but only once.
        if (boot != null && sureBoot != null && boot != sureBoot) value = maxOf(value, sureValue + maxOf(elapsed, wall - sureWall))
        val dateMoved = dateChanged || kotlin.math.abs(dateWent - ran) > DATE_MOVED_MS
        if (!sameStart || dateMoved || step >= SAVE_EVERY_MS || (boot != null) != lastWasSure || boot != null && boot != sureBoot) {
            save(value, elapsed, wall, boot, sureValue, sureWall)
        }
        return value
    }

    // NOTE: commit, not apply: the phone may be switched off right after its date was changed.
    @Suppress("ApplySharedPref")
    private fun save(value: Long, elapsed: Long, wall: Long, boot: Int?, sureValue: Long, sureWall: Long) {
        val edit = store.edit().putLong(KEY_VALUE, value).putLong(KEY_ELAPSED, elapsed).putLong(KEY_WALL, wall).putBoolean(KEY_SURE, boot != null)
        // An unreadable counter never replaces the last known one.
        if (boot != null) edit.putInt(KEY_SURE_BOOT, boot)
        edit.putLong(KEY_SURE_VALUE, if (boot != null) value else sureValue).putLong(KEY_SURE_WALL, if (boot != null) wall else sureWall)
        edit.commit()
    }

    companion object {
        private const val KEY_VALUE = "value"
        private const val KEY_ELAPSED = "elapsed"
        private const val KEY_WALL = "wall"

        /** Was the start counter readable at the last reading, and the state of the last reading where it was. */
        private const val KEY_SURE = "sure"
        private const val KEY_SURE_BOOT = "sure_boot"
        private const val KEY_SURE_VALUE = "sure_value"
        private const val KEY_SURE_WALL = "sure_wall"
        private const val NO_BOOT = -1
        private const val TAG = "WaitingClock"
        private const val HOUR_MS = 3_600_000L

        /** The two clocks drift a little. Up to this much is no change of the date, unless the phone says that it was. */
        private const val DATE_MOVED_MS = 1_000L

        /** An empty battery can lose the date. Then only the time since the last save is lost with it. */
        private const val SAVE_EVERY_MS = 10L * 60 * 1000

        @Volatile
        private var instance: WaitingClock? = null

        fun get(context: Context): WaitingClock = instance ?: synchronized(this) {
            instance ?: context.applicationContext.let { app ->
                WaitingClock(
                    app.getSharedPreferences("waiting_clock", Context.MODE_PRIVATE),
                    SystemClock::elapsedRealtime,
                    { BootClock.bootCountNow(app) },
                    System::currentTimeMillis,
                ).also { instance = it }
            }
        }
    }
}

/** The phone's date was changed. The clock has to store that now, or the next restart would count the change as time. */
class WaitingClockReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_TIME_CHANGED) WaitingClock.get(context).onDateChanged()
    }
}
