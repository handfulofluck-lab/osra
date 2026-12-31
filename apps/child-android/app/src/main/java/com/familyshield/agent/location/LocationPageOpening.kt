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
    const val LOAD_MS = 2_000L

    /**
     * The main page of Settings, which Android 14 can pass on the way to another page. It stays underneath: whoever goes
     * back from the page is on it.
     */
    private val ON_THE_WAY = setOf("DeepLinkHomepageActivity", "DeepLinkHomepageActivityInternal")

    @Volatile private var openedAtMs: Long? = null
    @Volatile private var namedAtMs = 0L

    /** Whether a page has been named since the tap. The stopover on the way isn't one. */
    @Volatile private var arrived = false

    /** The class of the newest page of Settings, see [named]. */
    @Volatile var pageClass: String? = null
        private set

    fun opened(nowMs: Long) {
        openedAtMs = nowMs
        arrived = false
    }

    fun cancel() {
        openedAtMs = null
    }

    /** For tests. */
    internal fun forget() {
        cancel()
        arrived = false
        pageClass = null
        namedAtMs = 0L
    }

    /**
     * A window of Settings came to the front with [windowClass], at [atMs] by the event's own clock.
     *
     * Not every one is a page. Before a page Android shows a start picture, which is a plain view
     * (`android.widget.FrameLayout`, on the Samsung A33 0.2 s before the Location page). It says nothing about the page.
     * A dialog does count: it closes the page, as before. And the events can come in the wrong order: on Android 14 the stopover was told after the page. Their clock counts.
     */
    fun named(windowClass: String?, atMs: Long) {
        if (windowClass == null || isPlainView(windowClass)) return
        if (atMs < namedAtMs) return
        pageClass = windowClass
        namedAtMs = atMs
        if (atMs >= (openedAtMs ?: 0L) && LocationOffPolicy.simpleName(windowClass) !in ON_THE_WAY) arrived = true
    }

    private fun isPlainView(windowClass: String) =
        windowClass.startsWith("android.widget.") || windowClass.startsWith("android.view.") ||
            windowClass.startsWith("androidx.") && ".widget." in windowClass

    /** How long the page still has, 0 when no page is opening. */
    fun remainingMs(nowMs: Long): Long {
        val opened = openedAtMs ?: return 0L
        val passed = nowMs - opened
        return if (passed in 0 until LOAD_MS) LOAD_MS - passed else 0L
    }

    /** What is known about the page. A name from before the tap is the one of an older page. */
    fun load(nowMs: Long): PageLoad = when {
        remainingMs(nowMs) == 0L -> PageLoad.DONE
        arrived -> PageLoad.CONTENT_UNKNOWN
        else -> PageLoad.CLASS_UNKNOWN
    }
}
