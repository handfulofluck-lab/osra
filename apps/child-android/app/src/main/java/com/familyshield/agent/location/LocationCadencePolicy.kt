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
}
