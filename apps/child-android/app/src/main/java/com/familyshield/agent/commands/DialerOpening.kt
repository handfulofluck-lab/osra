package com.familyshield.agent.commands

/**
 * The dialer from the tap on Lock's "Emergency call" or "Call a parent" until it is in front. Until then another
 * window can still be named as the one in front, and Lock must not come up over the dialer that is about to open.
 * The time counts from the tap and nothing makes it longer; a new tap starts a new wait.
 */
class DialerOpening {
    @Volatile private var tappedAtMs: Long? = null
    @Volatile private var openedAtMs: Long? = null
    @Volatile private var seenAtMs: Long? = null

    /** The tap on the clock of Android's events, which stands still while the phone sleeps. */
    @Volatile var tappedUptimeMs: Long = 0L
        private set

    fun tapped(nowElapsedMs: Long, nowUptimeMs: Long) {
        tappedUptimeMs = nowUptimeMs
        tappedAtMs = nowElapsedMs
        openedAtMs = nowElapsedMs
        seenAtMs = null
    }

    /** The dialer is in front, so from here on the normal rule for the dialer applies. True the first time after a tap. */
    fun seen(nowElapsedMs: Long): Boolean {
        val first = seenAtMs == null
        tappedAtMs = null
        seenAtMs = nowElapsedMs
        return first
    }

    /** True when the dialer was seen in front after this moment. */
    fun seenSince(elapsedMs: Long): Boolean = seenAtMs.let { it != null && it >= elapsedMs }

    /** The child went on from the dialer to something else. */
    fun left() {
        openedAtMs = null
    }

    /** How long ago the dialer was opened from here, or null when there was none or the child left it. */
    fun sinceOpenedMs(nowElapsedMs: Long): Long? = openedAtMs?.let { nowElapsedMs - it }?.takeIf { it >= 0L }

    /** What is left of the wait, or 0 when there is none. */
    fun remainingMs(nowElapsedMs: Long): Long {
        val sinceTap = nowElapsedMs - (tappedAtMs ?: return 0L)
        return if (sinceTap in 0 until LIMIT_MS) LIMIT_MS - sinceTap else 0L
    }

    companion object {
        const val LIMIT_MS: Long = 3_000L
    }
}
