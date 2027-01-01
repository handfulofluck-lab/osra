package com.familyshield.agent.location

import android.util.Log
import com.familyshield.agent.location.LocationOffPolicy.PageLoad

/**
 * #1438: the short time after the child taps "Open location settings", in which that page opens.
 *
 * Android tells OSRA about a new page in steps. For some milliseconds the page is in front and its class, its title or its
 * texts are still missing, or are those of the page before. The block came back over the right page in that time.
 *
 * A tap on our own button starts it, or [entered], and it ends by itself after [LOAD_MS]. All times are `SystemClock.uptimeMillis`,
 * the clock of the accessibility events.
 */
object LocationPageOpening {

    /** Long enough for a slow phone, too short to use another page. The page is looked at again when it ends. */
    const val LOAD_MS = 5_000L
    private const val ENTERED_LOAD_MS = 2_000L

    /** How much older than its arrival a message about a page can be. It is taken off the time of [entered]. */
    const val TOLD_LATE_MS = 500L

    /** The newest page a package of Settings named since the tap. */
    data class Page(val packageName: String, val windowClass: String, val atMs: Long)

    @Volatile private var openedAtMs: Long? = null
    @Volatile private var openingForMs = LOAD_MS
    @Volatile private var reportName = false
    @Volatile private var nameReported = false

    @Volatile var page: Page? = null
        private set

    fun opened(nowMs: Long) = begin(nowMs, LOAD_MS, report = true)

    private fun begin(atMs: Long, durationMs: Long, report: Boolean = false) {
        page = null
        nameReported = false
        reportName = report
        openingForMs = durationMs
        openedAtMs = atMs
    }

    /**
     * Settings came to the front on a way of their own while our location right is missing, perhaps with the page on which
     * it is given back. That page gets the same chance to say its name, but a shorter one. The event that brought it may
     * already carry the name, or a name told a moment before.
     */
    fun entered(packageName: String, windowClass: String?, atMs: Long, nowMs: Long) {
        if (remainingMs(nowMs) > 0L) return
        begin(nowMs - TOLD_LATE_MS, ENTERED_LOAD_MS)
        named(packageName, windowClass, atMs)
    }

    fun cancel() {
        openedAtMs = null
        openingForMs = LOAD_MS
        reportName = false
        nameReported = false
        page = null
    }

    /**
     * A window of Settings came to the front with [windowClass], at [atMs] by the event's own clock.
     *
     * A class that names no page ([LocationOffPolicy.namesNoPage]) says nothing before the page is there. Nor does one that
     * is told after the page although it is older, as on Android 14.
     */
    fun named(packageName: String, windowClass: String?, atMs: Long) {
        val tappedAtMs = openedAtMs ?: return
        if (windowClass == null) return
        val before = page
        if (before == null) {
            if (LocationOffPolicy.namesNoPage(windowClass) || atMs in 1L until tappedAtMs) return
        } else if (LocationOffPolicy.namesNoPage(windowClass) && before.packageName == packageName && atMs in tappedAtMs..before.atMs) {
            return
        }
        page = Page(packageName, windowClass, atMs)
        if (reportName && !nameReported) {
            nameReported = true
            Log.i("LocationPageOpening", "named_after_ms=${atMs - tappedAtMs}")
        }
    }

    /** How long the page still has, 0 when no page is opening. */
    fun remainingMs(nowMs: Long): Long {
        val opened = openedAtMs ?: return 0L
        val duration = openingForMs
        val passed = nowMs - opened
        return if (passed in 0 until duration) duration - passed else 0L
    }

    /** What is known about the page. A name from before the tap is the one of an older page. */
    fun load(nowMs: Long): PageLoad = when {
        remainingMs(nowMs) == 0L -> PageLoad.DONE
        page != null -> PageLoad.CONTENT_UNKNOWN
        else -> PageLoad.CLASS_UNKNOWN
    }
}
