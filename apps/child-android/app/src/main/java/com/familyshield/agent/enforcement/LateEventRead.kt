package com.familyshield.agent.enforcement

/**
 * #741 AB01: an event names the app we have just raised over, while Android names no active window.
 *
 * That app may really be back, or it may have stopped already and its last event is late. Going Home at once
 * in the second case buries the block screen that is still being started. So the service reads the windows
 * again, every [READ_EVERY_MS], at most [MAX_READS] times, and then always decides. Ruling: Ahmed, 23 Dec 2026.
 */
object LateEventRead {
    const val READ_EVERY_MS: Long = 250L
    const val MAX_READS: Int = 4

    enum class Result(val word: String) {
        /** A window names the app: it is back, and gets Home and its block screen as always. */
        NAMED("named"),
        OWN("own"),
        LAUNCHER("launcher"),
        /** Some other app is in front, and is judged like any app in front. */
        OTHER("other"),
        READ_AGAIN("again"),
        /** Still no active window after the last read. The event is then believed: Home. */
        UNREADABLE("unreadable"),
    }

    /** [reads] counts this read too. */
    fun decide(snapshot: WindowSnapshot, pkg: String, ownPackage: String, homePackages: Set<String>, reads: Int): Result {
        val active = snapshot.activePackage
        return when {
            active == pkg || snapshot.windows.any { it.packageName == pkg } -> Result.NAMED
            active == ownPackage -> Result.OWN
            active != null && active in homePackages -> Result.LAUNCHER
            active != null -> Result.OTHER
            reads < MAX_READS -> Result.READ_AGAIN
            else -> Result.UNREADABLE
        }
    }
}
