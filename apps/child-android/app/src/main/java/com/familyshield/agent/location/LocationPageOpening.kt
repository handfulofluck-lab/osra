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

    /** What Android shows before a page is drawn, on the Samsung A33 0.2 s before the Location page. No other view counts. */
    private const val START_PICTURE = "android.widget.FrameLayout"

    /** The newest page a package of Settings named since the tap. */
    data class Page(val packageName: String, val windowClass: String, val atMs: Long)

    @Volatile private var openedAtMs: Long? = null

    @Volatile var page: Page? = null
        private set

    /** The last thing Settings told is a stopover from before [page]. */
    @Volatile private var stopoverToldLate = false

    fun opened(nowMs: Long) {
        forget()
        openedAtMs = nowMs
    }

    /** Nothing of an opening counts any more: it failed, our page is back, or Location is on. */
    fun forget() {
        openedAtMs = null
        page = null
        stopoverToldLate = false
    }

    /**
     * A window of Settings came to the front with [windowClass], at [atMs] by the event's own clock.
     *
     * Two of them say nothing about the page, and only these two: what comes before the page is named (the start picture and
     * the stopover), and a stopover that is told after the page although it is older. Everything else counts, as before.
     */
    fun named(packageName: String, windowClass: String?, atMs: Long) {
        val tappedAtMs = openedAtMs ?: return
        if (windowClass == null) return
        val before = page
        val isStopover = LocationOffPolicy.simpleName(windowClass) in ON_THE_WAY
        stopoverToldLate = isStopover && before?.packageName == packageName && atMs in tappedAtMs..before.atMs
        if (stopoverToldLate) return
        if (before == null && (isStopover || windowClass == START_PICTURE || atMs in 1L until tappedAtMs)) return
        page = Page(packageName, windowClass, atMs)
    }

    /** The class to judge Settings by. [lastClass] is the last one the package told, which counts unless it came too late. */
    fun classOf(packageName: String, lastClass: String?, load: PageLoad): String? = when {
        load == PageLoad.CLASS_UNKNOWN -> null
        stopoverToldLate && page?.packageName == packageName -> page?.windowClass
        else -> lastClass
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
