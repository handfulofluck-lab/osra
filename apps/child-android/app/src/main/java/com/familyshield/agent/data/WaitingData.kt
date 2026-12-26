package com.familyshield.agent.data

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.os.SystemClock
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
    @Synchronized
    fun now(): Long {
        val elapsed = elapsedMs()
        val wall = wallMs()
        val boot = bootCount() ?: NO_BOOT
        if (!store.contains(KEY_VALUE)) {
            save(wall, elapsed, wall, boot)
            return wall
        }
        val storedElapsed = store.getLong(KEY_ELAPSED, 0)
        val storedWall = store.getLong(KEY_WALL, 0)
        val storedBoot = store.getInt(KEY_BOOT, NO_BOOT)
        val sameStart = elapsed >= storedElapsed && (boot == storedBoot || boot == NO_BOOT || storedBoot == NO_BOOT)
        val step = if (sameStart) elapsed - storedElapsed else maxOf(elapsed, wall - storedWall)
        val value = store.getLong(KEY_VALUE, 0) + step
        val dateMoved = kotlin.math.abs((wall - storedWall) - (elapsed - storedElapsed)) > DATE_MOVED_MS
        if (!sameStart || dateMoved || step >= SAVE_EVERY_MS || boot != storedBoot) save(value, elapsed, wall, boot)
        return value
    }

    // NOTE: commit, not apply: the phone may be switched off right after its date was changed.
    @Suppress("ApplySharedPref")
    private fun save(value: Long, elapsed: Long, wall: Long, boot: Int) {
        store.edit().putLong(KEY_VALUE, value).putLong(KEY_ELAPSED, elapsed).putLong(KEY_WALL, wall).putInt(KEY_BOOT, boot).commit()
    }

    companion object {
        private const val KEY_VALUE = "value"
        private const val KEY_ELAPSED = "elapsed"
        private const val KEY_WALL = "wall"
        private const val KEY_BOOT = "boot"
        private const val NO_BOOT = -1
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
        if (intent.action == Intent.ACTION_TIME_CHANGED) WaitingClock.get(context).now()
    }
}
