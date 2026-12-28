package com.familyshield.agent.location

/**
 * #1357 (M6): the child must post a location fix at least once every four hours with no parent
 * action — parent app closed, child app swiped away, foreground service killed. Pure JVM, so the
 * boundary is tested with a fake clock rather than argued about.
 */
object LocationCadencePolicy {

    /** Karim's contract: one fix per four hours, no extra wakeups beyond that. */
    const val FOUR_HOURS_MS: Long = 4L * 60L * 60L * 1000L

    /**
     * True when no fix has ever been recorded, or the newest one is at or past the four-hour
     * boundary. `lastFixAtMs` is the upload time the child stored, not the fix's own timestamp: a
     * fix that arrived late still counts from when it reached the server.
     */
    fun isDue(lastFixAtMs: Long?, nowMs: Long): Boolean =
        lastFixAtMs == null || nowMs - lastFixAtMs >= FOUR_HOURS_MS

    /**
     * How long to wait before the next attempt, measured from the last usable fix rather than from the
     * moment the work was enqueued (Codex, #1361). A fixed four-hour period that ticks at 3h59m skips the
     * upload and would otherwise not try again until 8h; scheduling from the fix makes that tick land one
     * minute later instead. Never negative: a fix already past the boundary means "run as soon as allowed".
     * Clamped at four hours in both directions: a wall clock that jumps backwards must not stall the
     * fallback for days (Hydrogen, #1361).
     */
    fun delayUntilDue(lastFixAtMs: Long?, nowMs: Long): Long {
        if (lastFixAtMs == null) return 0L
        val remaining = lastFixAtMs + FOUR_HOURS_MS - nowMs
        return remaining.coerceIn(0L, FOUR_HOURS_MS)
    }

    /**
     * Delay for the attempt that follows a settled run. [coolDown] is for the cases where following the
     * fix schedule would re-arm at zero and spin: consent paused, an unpaired device, or a run that gave
     * up. Those wait a full window instead (Hydrogen, #1361).
     */
    fun rearmDelayMs(lastFixAtMs: Long?, nowMs: Long, coolDown: Boolean): Long =
        if (coolDown) FOUR_HOURS_MS else delayUntilDue(lastFixAtMs, nowMs)
}
