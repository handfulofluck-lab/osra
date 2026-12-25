package com.familyshield.agent.enforcement

import com.familyshield.agent.data.WindowReason

/** What to do about one blocked package seen in one accessibility event (issue #175). */
data class BlockRaise(
    /** Start the block (or time-limit) screen now. */
    val raise: Boolean,
    /** Send `GLOBAL_ACTION_HOME` first, so the blocked app is no longer the window that comes back. */
    val goHome: Boolean,
    /** The blocked app is still visible after every raise this state allows: tell the parent, once. */
    val reportBypass: Boolean,
    /** When this episode began; with the package and layout it names the bypass alert (dedupe key). */
    val episodeStartMs: Long = 0L,
    /** Only an event names the app, just after its block screen was raised: read the windows again first. */
    val readAgain: Boolean = false,
) {
    companion object {
        val NOTHING = BlockRaise(raise = false, goHome = false, reportBypass = false)
        val READ_AGAIN = NOTHING.copy(readAgain = true)
    }
}

/**
 * Issue #175, the two cases #194 left open.
 *
 * **Normal layout (the Meet case, 2026-10-20).** A blocked call app's in-call screen comes back on top
 * of the block screen within a second. The retry budget, written for PiP and split screen where the
 * platform refuses to change state, turned that into a permanent "leave it alone", and the call carried
 * on. In the normal layout there is no budget any more: while the blocked app is the active window it
 * is sent Home and the block screen is raised again, at most once per [debounceMs] per package.
 *
 * **Picture-in-picture and split screen.** These can be states the platform will not change, so a
 * bounded number of raises still applies: [multiWindowRaises] per episode, each sending Home first in
 * PiP. If the blocked app is still visible after that, the parent hears about it once per episode
 * ([BlockRaise.reportBypass]) instead of the failure being logged and forgotten.
 *
 * An **episode** is one blocked package in one layout. It ends when an event shows no blocked app in
 * a window ([noBlockedWindow]), or when the package or the layout changes, so the next time the child
 * puts a blocked app in PiP it starts afresh. The episode deliberately does not follow
 * [WindowSnapshot.signature]: that string names the active window too, and our own block screen
 * becoming active would restart the count on every raise.
 *
 * Pure by construction (the clock is a parameter), so the JVM suite pins every bound.
 */
class BlockRaisePolicy(
    private val debounceMs: Long = DEFAULT_DEBOUNCE_MS,
    private val multiWindowRaises: Int = DEFAULT_MULTI_WINDOW_RAISES,
    private val floor: BypassAlertFloor = BypassAlertFloor(),
) {
    private val lastRaiseMs = HashMap<String, Long>()
    private var episode: String? = null
    private var episodeStartMs = 0L
    private var episodeRaises = 0
    private var bypassReported = false

    /** Issue #460: a raise waiting for the launcher after `GLOBAL_ACTION_HOME`, or null. */
    private var pending: PendingRaise? = null

    /** #741 AB01: how many fallback ticks the pending raise has already waited for Home to land. */
    private var fallbackWaits = 0

    /** Monotonic time of the Home the pending raise waits for; the wall clock can jump back, this cannot. */
    private var pendingSinceElapsedMs = 0L

    /** #741 AB01: the app the last deferred block screen was raised over, and when (monotonic). */
    private var raisedPkg: String? = null
    private var raisedAtElapsedMs = 0L

    /**
     * [elapsedMs] is monotonic and only ages the pending raise and the last raise; it defaults to [nowMs] for
     * the JVM rows. [eventOnly]: no window names [pkg] and Android names no active window, only the event does.
     */
    fun decide(
        pkg: String,
        layout: WindowLayout,
        blockedIsActive: Boolean,
        nowMs: Long,
        elapsedMs: Long = nowMs,
        eventOnly: Boolean = false,
    ): BlockRaise {
        val key = "$pkg|$layout"
        if (key != episode) {
            episode = key
            episodeStartMs = nowMs
            episodeRaises = 0
            bypassReported = false
        }
        val last = lastRaiseMs[pkg]
        // A backwards clock (now < last) must not suppress raises forever, as in AppBlocker.
        val debounced = last != null && nowMs - last in 0 until debounceMs
        if (layout == WindowLayout.NORMAL) {
            // #741 AB01/AB05: our Home has not been answered by its raise yet. A second Home now would land
            // on top of that raise. The ticks end the wait after [MAX_PENDING_MS]; no event restarts it. If
            // the ticks are ever lost, the wait ends here instead, so a blocked app cannot stay open.
            val waiting = pending != null
            if (waiting && elapsedMs - pendingSinceElapsedMs in 0..PENDING_HOLD_MS) return BlockRaise.NOTHING
            if (debounced && !waiting) return BlockRaise.NOTHING
            // #741 AB01: only for the app just raised over, and counted from that raise. No event moves the end.
            val justRaised = pkg == raisedPkg && elapsedMs - raisedAtElapsedMs in 0..EVENT_ONLY_HOLD_MS
            if (eventOnly && blockedIsActive && justRaised && !waiting) return BlockRaise.READ_AGAIN
            lastRaiseMs[pkg] = nowMs
            return BlockRaise(raise = true, goHome = blockedIsActive, reportBypass = false)
        }
        if (episodeRaises < multiWindowRaises) {
            if (debounced) return BlockRaise.NOTHING
            lastRaiseMs[pkg] = nowMs
            episodeRaises++
            return BlockRaise(
                raise = true,
                goHome = layout == WindowLayout.PICTURE_IN_PICTURE || blockedIsActive,
                reportBypass = false,
            )
        }
        if (bypassReported) return BlockRaise.NOTHING
        bypassReported = true
        // #443 review: a PiP window that blinks out of getWindows() and back starts a new episode; the
        // raises may restart, the parent hears once per floor.
        if (!floor.tryReport(pkg, nowMs)) return BlockRaise.NOTHING
        return BlockRaise(raise = false, goHome = false, reportBypass = true, episodeStartMs = episodeStartMs)
    }

    /**
     * #741 AB01/AB05: the deferred block screen for [pkg] was raised just now. The spacing to the next Home
     * counts from here, not from the decision: the raise comes up to [MAX_PENDING_MS] later, and
     * counting from the decision let a second Home follow it within milliseconds and bury it.
     */
    fun noteRaised(pkg: String, nowMs: Long, elapsedMs: Long = nowMs) {
        lastRaiseMs[pkg] = nowMs
        raisedPkg = pkg
        raisedAtElapsedMs = elapsedMs
    }

    /** An event with no blocked app in any window ends the episode. */
    fun noBlockedWindow() {
        episode = null
        episodeRaises = 0
        bypassReported = false
    }

    /**
     * Issue #460: `GLOBAL_ACTION_HOME` was just sent for [pkg], so the block screen must **wait** for the
     * launcher instead of racing it.
     *
     * On the Flip4 the launch order came out `BlockActivity`, then Home, so the launcher landed on top and
     * the child saw no block screen at all — 4 of 4 tries. Both calls are asynchronous and nothing ordered
     * them. The raise is therefore deferred to the next event that shows a launcher in front, with a
     * fallback for launchers that report no such event ([DEFAULT_HOME_FALLBACK_MS]).
     */
    fun noteHomeSent(pkg: String, blocked: Boolean, nowMs: Long, window: WindowReason? = null, layout: WindowLayout = WindowLayout.NORMAL, elapsedMs: Long = nowMs) {
        pendingSinceElapsedMs = elapsedMs
        pending = PendingRaise(pkg, blocked, nowMs, window, layout)
        fallbackWaits = 0
    }

    /**
     * #741 AB01/AB05: the child opened another blocked app while a raise was pending. No second Home goes
     * out, but the screen must name the app now in front. The wait itself is untouched: same start, same
     * ticks used, same hard end. Returns the package it replaced, or null when nothing changed.
     */
    fun retargetPending(pkg: String, blocked: Boolean, window: WindowReason? = null): String? {
        val waiting = pending ?: return null
        if (waiting.pkg == pkg) return null
        pending = waiting.copy(pkg = pkg, blocked = blocked, window = window)
        return waiting.pkg
    }

    /**
     * Issue #460: advance a deferred raise. Returns what to raise when it is time, or null to keep waiting.
     *
     * Raises when the launcher is in front (the Home we asked for has landed) or when the fallback has
     * expired. Either way the pending raise is cleared, so repeated launcher events cannot raise in a
     * loop — the "once, not a loop" half of the row.
     */
    fun launcherFront(
        launcherFront: Boolean,
        nowMs: Long,
        fallbackMs: Long = DEFAULT_HOME_FALLBACK_MS,
    ): PendingRaise? {
        val waiting = pending ?: return null
        val expired = nowMs - waiting.sinceMs >= fallbackMs
        if (!launcherFront && !expired) return null
        pending = null
        return waiting
    }

    /** The raise that is waiting for the launcher, or null. For the service's fallback scheduling. */
    fun pendingRaise(): PendingRaise? = pending

    /**
     * #741 AB01 (hosted emulator, 13 Dec): the fallback tick.
     *
     * The block screen used to start before our Home had landed (a stale launcher event, or the 500 ms
     * fallback under load), and Home then buried it behind the launcher with no blocked window left to
     * trigger another raise. Raise when the blocked app has left the screen; while it is still
     * there, Home has not landed yet, so wait one more tick, at most [MAX_FALLBACK_WAITS] times. After
     * that the raise goes ahead anyway, so a Home that never lands cannot leave the app unblocked.
     * Counted in ticks, not read from the clock, for the reason given on the service's fallback (#460).
     */
    fun fallbackTick(pendingPkgStillVisible: Boolean): FallbackStep {
        val waiting = pending ?: return FallbackStep.Idle
        if (pendingPkgStillVisible && fallbackWaits < MAX_FALLBACK_WAITS) {
            fallbackWaits++
            return FallbackStep.Wait
        }
        pending = null
        fallbackWaits = 0
        return FallbackStep.Raise(waiting)
    }

    /** What the fallback tick does: raise this, wait one more tick, or idle (no raise is pending). */
    sealed interface FallbackStep {
        data class Raise(val raise: PendingRaise) : FallbackStep
        object Wait : FallbackStep
        object Idle : FallbackStep
    }

    /** Forget a deferred raise without raising it (consent paused, a new episode, the service stopping). */
    fun clearPendingRaise() {
        pending = null
        fallbackWaits = 0
    }

    /** A deferred raise: which package, whether the block or the time-limit screen, and since when. */
    /**
     * Issue #473: the window travels with the pending raise. The raise happens after a launcher event or
     * the fallback, and asking again then would name whatever rule is current rather than the one that
     * blocked — a rules sync in between is enough to change the answer.
     */
    data class PendingRaise(
        val pkg: String,
        val blocked: Boolean,
        val sinceMs: Long,
        val window: WindowReason? = null,
        /** Picture-in-picture and split screen keep their own rules: no [noteRaised], no check afterwards. */
        val layout: WindowLayout = WindowLayout.NORMAL,
    )

    companion object {
        /** The issue's spacing: never faster than once a second per package. */
        const val DEFAULT_DEBOUNCE_MS: Long = 1_000L

        /** #741 AB01: one look right after that spacing, because the events within it led to nothing. */
        const val LOOK_AFTER_RAISE_MS: Long = DEFAULT_DEBOUNCE_MS + 50L

        /** #741 AB01: that look and at most seven more, while our block screen is on its way out and nothing else is there yet. */
        const val MAX_LOOKS: Int = 8
        const val LOOK_AGAIN_MS: Long = 250L

        /** "If the PiP window survives two tries": two raises, then the parent is told. */
        const val DEFAULT_MULTI_WINDOW_RAISES: Int = 2

        /** One bypass alert per app per ten minutes, however often the episode restarts ([BypassAlertFloor]). */
        const val DEFAULT_BYPASS_FLOOR_MS: Long = BypassAlertFloor.DEFAULT_FLOOR_MS

        /** Issue #460: how long to wait for the launcher before raising anyway. */
        const val DEFAULT_HOME_FALLBACK_MS: Long = 500L

        /** #741 AB01: the spacing of the extra fallback ticks while the blocked app is still on screen. */
        const val HOME_RECHECK_MS: Long = 250L

        /** #741 AB01: at most six extra ticks (1.5 s past the first fallback), then the raise goes ahead. */
        const val MAX_FALLBACK_WAITS: Int = 6

        /** The hard end of a pending raise, 2 s: the first fallback and every extra tick. */
        const val MAX_PENDING_MS: Long = DEFAULT_HOME_FALLBACK_MS + MAX_FALLBACK_WAITS * HOME_RECHECK_MS

        /** How long a pending raise may hold back a Home when no tick ends it: [MAX_PENDING_MS] and a margin. */
        const val PENDING_HOLD_MS: Long = MAX_PENDING_MS + 500L

        /** #741 AB01: how long after a raise an event alone does not send Home at once ([LateEventRead]). */
        const val EVENT_ONLY_HOLD_MS: Long = 2_500L
    }
}
