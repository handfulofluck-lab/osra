package com.familyshield.agent.sos

/**
 * SOS from the tap that opens it, and through its countdown, for the callers that ask whether Lock may come up.
 * The screen itself reports that it is visible ([SosActivity.isShowing]); this holds the two moments it can't: the
 * tap before the screen has started, and a countdown while the screen is covered or dark. Both end by themselves.
 */
class SosOpening {
    @Volatile private var askedAtMs: Long? = null

    @Volatile private var countingSinceMs: Long? = null

    /** The tap itself. Unlike [askedAtMs] it stays when the screen has started, because Android can still remove it. */
    @Volatile private var tappedAtMs: Long? = null

    fun asked(nowElapsedMs: Long) {
        askedAtMs = nowElapsedMs
        tappedAtMs = nowElapsedMs
    }

    fun started() {
        askedAtMs = null
    }

    fun counting(nowElapsedMs: Long) {
        countingSinceMs = nowElapsedMs
    }

    fun closed() {
        askedAtMs = null
        tappedAtMs = null
        countingSinceMs = null
    }

    fun isOpening(nowElapsedMs: Long): Boolean = askedAtMs.within(OPEN_LIMIT_MS, nowElapsedMs)

    fun isCounting(nowElapsedMs: Long): Boolean = countingSinceMs.within(COUNT_LIMIT_MS, nowElapsedMs)

    /** The countdown itself, for our own Home and our own screens: shorter than [isCounting], so it is no way out. */
    fun holdsForCountdown(nowElapsedMs: Long): Boolean = countingSinceMs.within(OPEN_LIMIT_MS, nowElapsedMs)

    enum class Next { DONE, LATER, OPEN }

    /**
     * Asked [REOPEN_AFTER_MS] after a tap: whether SOS has to be opened once more. Once for each tap, never after the
     * child or a parent closed it, and later while something that comes first ([busy]) is in front.
     */
    fun next(nowElapsedMs: Long, visible: Boolean, busy: Boolean): Next {
        if (visible || !tappedAtMs.within(OPEN_LIMIT_MS, nowElapsedMs)) {
            tappedAtMs = null
            return Next.DONE
        }
        if (busy) return Next.LATER
        tappedAtMs = null
        return Next.OPEN
    }

    private fun Long?.within(limitMs: Long, nowElapsedMs: Long): Boolean =
        this != null && nowElapsedMs - this in 0 until limitMs

    companion object {
        /** A screen that has not started by then is not coming. */
        const val OPEN_LIMIT_MS: Long = 10_000L

        /** By then the screen is normally up. */
        const val REOPEN_AFTER_MS: Long = 2_000L

        /** The countdown (5 s) and the first tries to send. */
        const val COUNT_LIMIT_MS: Long = 30_000L
    }
}
