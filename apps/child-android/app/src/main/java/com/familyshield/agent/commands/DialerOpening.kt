package com.familyshield.agent.commands

/**
 * The dialer from the tap on Lock's "Emergency call" or "Call a parent" until it is in front. Until then another
 * window can still be named as the one in front, and Lock must not come up over the dialer that is about to open.
 * The time counts from the tap and nothing makes it longer; a new tap starts a new wait.
 */
class DialerOpening {
    @Volatile private var tappedAtMs: Long? = null

    fun tapped(nowElapsedMs: Long) {
        tappedAtMs = nowElapsedMs
    }

    /** The dialer is in front, so from here on the normal rule for the dialer applies. */
    fun seen() {
        tappedAtMs = null
    }

    /** What is left of the wait, or 0 when there is none. */
    fun remainingMs(nowElapsedMs: Long): Long {
        val sinceTap = nowElapsedMs - (tappedAtMs ?: return 0L)
        return if (sinceTap in 0 until LIMIT_MS) LIMIT_MS - sinceTap else 0L
    }

    companion object {
        const val LIMIT_MS: Long = 3_000L
    }
}
