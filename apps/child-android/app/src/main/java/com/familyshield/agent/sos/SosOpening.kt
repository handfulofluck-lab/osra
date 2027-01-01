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

    /** The screen went dark with SOS in front. Android brings SOS back a moment after the phone is used again. */
    private var leftInTheDark = false

    private var backByMs: Long? = null

    fun asked(nowElapsedMs: Long) {
        askedAtMs = nowElapsedMs
        tappedAtMs = nowElapsedMs
    }

    fun started() {
        askedAtMs = null
        leftInTheDark = false
    }

    fun counting(nowElapsedMs: Long) {
        countingSinceMs = nowElapsedMs
    }

    fun closed() {
        askedAtMs = null
        tappedAtMs = null
        countingSinceMs = null
        leftInTheDark = false
    }

    /** "Cancel" does nothing in the first second (#2599): the countdown goes on, and so does what protects it. */
    fun cancelTapped(state: SosStateMachine.State) {
        if (state is SosStateMachine.State.Cancelled) closed()
    }

    fun leftInTheDark() {
        leftInTheDark = true
        backByMs = null
    }

    /** Something else came to the front first. */
    fun endWaitAfterDark() {
        leftInTheDark = false
    }

    /**
     * Asked on a phone that is on and unlocked: how long SOS still has to be back in front. The time starts with the
     * first question and is given once for each time the screen went dark.
     */
    fun comesBackWithinMs(nowElapsedMs: Long): Long {
        if (!leftInTheDark) return 0L
        val by = backByMs ?: (nowElapsedMs + BACK_AFTER_DARK_MS).also { backByMs = it }
        if (nowElapsedMs >= by) leftInTheDark = false
        return (by - nowElapsedMs).coerceAtLeast(0L)
    }

    fun isOpening(nowElapsedMs: Long): Boolean = askedAtMs.within(OPEN_LIMIT_MS, nowElapsedMs)

    fun isCounting(nowElapsedMs: Long): Boolean = countingSinceMs.within(COUNT_LIMIT_MS, nowElapsedMs)

    /** The countdown itself, for our own Home and our own screens: shorter than [isCounting]. Another app in front ends it. */
    fun holdsForCountdown(nowElapsedMs: Long): Boolean = countingSinceMs.within(OPEN_LIMIT_MS, nowElapsedMs)

    /**
     * Whether SOS can be over for the child although Android has not stopped its screen yet. Not in the first moments
     * after the tap, when SOS still comes back once, and not while anything of it is [pending].
     */
    fun canBeLeft(nowElapsedMs: Long, pending: Boolean): Boolean =
        !pending && !isOpening(nowElapsedMs) && !tappedAtMs.within(REOPEN_AFTER_MS, nowElapsedMs)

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

        const val BACK_AFTER_DARK_MS: Long = 1_000L

        /** The countdown (5 s) and the first tries to send. */
        const val COUNT_LIMIT_MS: Long = 30_000L
    }
}
