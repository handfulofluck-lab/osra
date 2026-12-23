package com.familyshield.agent.sos

/**
 * SOS from the tap that opens it, and through its countdown, for the callers that ask whether Lock may come up.
 * The screen itself reports that it is visible ([SosActivity.isShowing]); this holds the two moments it can't: the
 * tap before the screen has started, and a countdown while the screen is covered or dark. Both end by themselves.
 */
class SosOpening {
    @Volatile private var askedAtMs: Long? = null

    @Volatile private var countingSinceMs: Long? = null

    fun asked(nowElapsedMs: Long) {
        askedAtMs = nowElapsedMs
    }

    fun started() {
        askedAtMs = null
    }

    fun counting(nowElapsedMs: Long) {
        countingSinceMs = nowElapsedMs
    }

    fun closed() {
        askedAtMs = null
        countingSinceMs = null
    }

    fun isOpening(nowElapsedMs: Long): Boolean = askedAtMs.within(OPEN_LIMIT_MS, nowElapsedMs)

    fun isCounting(nowElapsedMs: Long): Boolean = countingSinceMs.within(COUNT_LIMIT_MS, nowElapsedMs)

    private fun Long?.within(limitMs: Long, nowElapsedMs: Long): Boolean =
        this != null && nowElapsedMs - this in 0 until limitMs

    companion object {
        /** A screen that has not started by then is not coming. */
        const val OPEN_LIMIT_MS: Long = 10_000L

        /** The countdown (5 s) and the first tries to send. */
        const val COUNT_LIMIT_MS: Long = 30_000L
    }
}
