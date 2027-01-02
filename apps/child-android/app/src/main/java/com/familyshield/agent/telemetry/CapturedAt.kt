package com.familyshield.agent.telemetry

import android.content.Context
import android.os.SystemClock

/**
 * A moment on the running clock, which a changed date does not move and which counts while the phone sleeps. It means
 * something only until the phone restarts, so it carries the boot counter. The clock alone cannot show a restart: some
 * time after it, the new clock is ahead of the old value again.
 */
data class CapturedAt(val elapsedMs: Long, val bootCount: Int?) {
    /** How long ago this was, or null when nobody can say. Ask right before every send. */
    fun agoMs(now: CapturedAt): Long? =
        (now.elapsedMs - elapsedMs).takeIf { bootCount != null && bootCount == now.bootCount && it >= 0 }

    companion object {
        fun now(context: Context) = CapturedAt(SystemClock.elapsedRealtime(), BootClock.bootCountNow(context))

        /** The server allows two minutes between the measurement and the arrival, so one try must end well before. */
        const val SEND_TIMEOUT_MS: Long = 60_000L
    }
}
