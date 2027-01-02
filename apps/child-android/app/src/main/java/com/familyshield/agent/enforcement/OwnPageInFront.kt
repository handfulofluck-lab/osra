package com.familyshield.agent.enforcement

/**
 * Which page of our own was the last to come to the front, as the pages themselves report it (FamilyShieldApp).
 *
 * The name that accessibility tells can be an older one: of several windows within 100 ms the service hears only the last
 * (#1438). Android reports the resume and pause of our own pages without such a gap.
 */
object OwnPageInFront {
    private val resumed = HashMap<Int, String>()
    private var last: String? = null

    @Synchronized
    fun onResumed(page: Any) {
        last = page.javaClass.name
        resumed[System.identityHashCode(page)] = page.javaClass.name
    }

    @Synchronized
    fun onPaused(page: Any) {
        resumed.remove(System.identityHashCode(page))
    }

    /**
     * True when [className] was the last page of ours in front and no other one is beside it. It stays true while a page of
     * another app opens over it, so the caller also asks whether the page is still visible.
     */
    @Synchronized
    fun isLast(className: String): Boolean = last == className && resumed.values.all { it == className }

    /** Another page of ours than [className] that is in front or was the last one there, or null when there is none. */
    @Synchronized
    fun otherThan(className: String): String? =
        resumed.values.firstOrNull { it != className } ?: last?.takeIf { it != className }

    /** Test hook. */
    @Synchronized
    internal fun reset() {
        resumed.clear()
        last = null
    }
}
