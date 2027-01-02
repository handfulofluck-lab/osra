package com.familyshield.agent.location

import android.util.Log
import com.familyshield.agent.location.LocationOffPolicy.PageLoad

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
    const val LOAD_MS = 5_000L

    /** The newest page a package of Settings named since the tap. */
    data class Page(val packageName: String, val windowClass: String, val atMs: Long)

    @Volatile private var openedAtMs: Long? = null
    @Volatile private var reported = false

    @Volatile var page: Page? = null
        private set

    fun opened(nowMs: Long) {
        page = null
        reported = false
        openedAtMs = nowMs
    }

    fun cancel() {
        openedAtMs = null
        reported = false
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
        if (!reported) {
            reported = true
            Log.i("LocationPageOpening", "named_after_ms=${atMs - tappedAtMs}")
        }
    }

    /** How long the page still has, 0 when no page is opening. */
    fun remainingMs(nowMs: Long): Long {
        val opened = openedAtMs ?: return 0L
        val passed = nowMs - opened
        return if (passed in 0 until LOAD_MS) LOAD_MS - passed else 0L
    }

    /** What is known about the page. A name from before the tap is the one of an older page. */
    fun load(nowMs: Long): PageLoad = when {
        remainingMs(nowMs) == 0L -> PageLoad.DONE
        page != null -> PageLoad.CONTENT_UNKNOWN
        else -> PageLoad.CLASS_UNKNOWN
    }
}
