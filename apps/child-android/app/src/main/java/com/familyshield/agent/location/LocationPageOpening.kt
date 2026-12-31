package com.familyshield.agent.location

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
    const val LOAD_MS = 12_000L

    /** Android's own stopover on the way to a page of Settings, seen on Android 14. */
    private val ON_THE_WAY = setOf("DeepLinkHomepageActivity", "DeepLinkHomepageActivityInternal")

    @Volatile private var openedAtMs: Long? = null
    @Volatile private var namedAtMs = 0L

    /** The class Settings last named a page with, see [named]. */
    @Volatile var pageClass: String? = null
        private set

    fun opened(nowMs: Long) {
        openedAtMs = nowMs
    }

    fun cancel() {
        openedAtMs = null
    }

    /**
     * A window of Settings came to the front with [windowClass], at [atMs] by the event's own clock.
     *
     * Not every one is a page. Before a page Android shows a start picture, which is a plain view
     * (`android.widget.FrameLayout`, on the Samsung A33 0.2 s before the Location page). It says nothing about the page.
     */
    fun named(windowClass: String?, atMs: Long) {
        if (windowClass == null || windowClass.startsWith("android.") || windowClass.startsWith("androidx.")) return
        if (LocationOffPolicy.simpleName(windowClass) in ON_THE_WAY) return
        pageClass = windowClass
        namedAtMs = atMs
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
        namedAtMs >= (openedAtMs ?: 0L) -> PageLoad.CONTENT_UNKNOWN
        else -> PageLoad.CLASS_UNKNOWN
    }
}
