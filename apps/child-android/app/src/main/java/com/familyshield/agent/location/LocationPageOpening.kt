package com.familyshield.agent.location

/**
 * #1438: the short time after the child taps "Open location settings", in which that page opens.
 *
 * Android tells OSRA about a new page in steps. For some milliseconds the page is in front and its class, its title or its
 * texts are still missing, or are those of the page before. The block came back over the right page in that time.
 *
 * Only a tap on our own button starts it, and it ends by itself after [LOAD_MS]. All times are `SystemClock.uptimeMillis`,
 * the clock of the accessibility events.
 */
object LocationPageOpening {

    /** Long enough for a slow phone, too short to use another page. The page is looked at again when it ends. */
    const val LOAD_MS = 2_000L

    @Volatile private var openedAtMs: Long? = null

    fun opened(nowMs: Long) {
        openedAtMs = nowMs
    }

    fun cancel() {
        openedAtMs = null
    }

    /** How long the page still has, 0 when no page is opening. */
    fun remainingMs(nowMs: Long): Long {
        val opened = openedAtMs ?: return 0L
        val passed = nowMs - opened
        return if (passed in 0 until LOAD_MS) 0L else 0L // planted fault, never merge
    }

    /** Whether Settings have named their page since the tap. Before that, a class we know is the one of an older page. */
    fun namedSince(settingsNamedAtMs: Long): Boolean = settingsNamedAtMs >= (openedAtMs ?: 0L)
}
