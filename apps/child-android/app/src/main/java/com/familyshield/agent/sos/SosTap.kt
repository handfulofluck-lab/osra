package com.familyshield.agent.sos

import android.content.Context
import android.os.SystemClock
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.telemetry.BootClock

/**
 * #2027: the moment of an SOS on the clock that counts since the phone started, sleep included, and ignores changes of
 * the time of day. [bootCount] says which start it belongs to: after a restart the clock begins again at zero.
 */
data class SosTap(val elapsedMs: Long, val bootCount: Int) {

    /** How long the SOS has waited, or null when that is not known: an SOS must never look older than it is. */
    fun waitedMs(nowElapsedMs: Long, nowBootCount: Int?): Long? =
        (nowElapsedMs - elapsedMs).takeIf { nowBootCount == bootCount && it >= 0 }

    companion object {
        /** Metadata key. The server takes the time of the press from it, not from `tappedAt`. */
        const val KEY_WAITED_MS: String = "waitedMs"

        /** Null when the phone does not say how often it was started. */
        fun now(context: Context): SosTap? =
            BootClock.bootCountNow(context)?.let { SosTap(SystemClock.elapsedRealtime(), it) }
    }
}

/**
 * How old a queued SOS is. The worker, the pace of its retries and the reconnect all ask here, so they cannot disagree
 * about the 24 hours.
 *
 * Within one start of the phone the clock of [SosTap] decides and the date plays no part: a date that jumps forward
 * must not throw away an SOS that is ten minutes old. After a restart, or without a usable [SosTap], only the date is
 * left. "It arrived late" does not use this: it needs [SosTap.waitedMs], which is null when the wait is not certain.
 */
internal fun SosAlertCodec.Queued.ageMs(nowMs: Long, nowElapsedMs: Long, nowBootCount: Int?): Long =
    tap?.waitedMs(nowElapsedMs, nowBootCount) ?: (nowMs - tappedAtMs)

internal fun SosAlertCodec.Queued.ageMs(context: Context): Long =
    ageMs(System.currentTimeMillis(), SystemClock.elapsedRealtime(), BootClock.bootCountNow(context))

/** The alert as it goes out now, with how long it has waited. To be called for every attempt. */
internal fun AlertDto.waitedSince(tap: SosTap?, nowElapsedMs: Long, nowBootCount: Int?): AlertDto {
    val waited = tap?.waitedMs(nowElapsedMs, nowBootCount) ?: return this
    return copy(metadata = metadata + (SosTap.KEY_WAITED_MS to waited.toString()))
}

internal fun AlertDto.waitedSince(tap: SosTap?, context: Context): AlertDto =
    waitedSince(tap, SystemClock.elapsedRealtime(), BootClock.bootCountNow(context))
