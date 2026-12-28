package com.familyshield.agent.commands

import android.os.SystemClock
import java.time.Instant
import okhttp3.Headers

/**
 * #1108: the time by the server, read from the answer that brought a command and carried on by the clock that runs
 * since the phone started. A phone whose date is wrong, or was moved, neither refuses a fresh PIN reset nor takes an
 * expired one. The iPhone has the same rule (`ServerClock` in `DeviceCommands.swift`).
 *
 * The answer was written a moment before it arrived, so this clock is late by that moment and never early.
 */
data class ServerClock(private val date: Instant, private val readAtElapsedMs: Long) {
    fun now(elapsedMs: Long = SystemClock.elapsedRealtime()): Instant =
        date.plusMillis((elapsedMs - readAtElapsedMs).coerceAtLeast(0L))

    companion object {
        /** Null when the answer has no readable `Date`; the caller then uses the phone's own time, as before. */
        fun from(headers: Headers, elapsedMs: Long = SystemClock.elapsedRealtime()): ServerClock? =
            headers.getDate("Date")?.let { ServerClock(it.toInstant(), elapsedMs) }
    }
}
