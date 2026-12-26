package com.familyshield.agent.escape

/** How long an app had the focus, read from Android's own log lines with their times in milliseconds. */
internal object FocusTimes {
    private const val ENTERING = "Focus entering"
    private const val LEAVING = "Focus leaving"

    /**
     * All the time [app] had the focus, also after its pause: the child can tap for as long as that. 0 when it never had
     * it; `null` when one stretch has no end in the log, so nothing is known.
     */
    fun focusedMs(log: List<Pair<Long, String>>, app: String): Long? {
        val stretches = stretches(log, app)
        return if (stretches.any { it.second == null }) null else stretches.sumOf { (since, end) -> end!! - since }
    }

    /** Start and end of each time [app] had the focus. It ends when its window loses the focus or another app's gets it. */
    fun stretches(log: List<Pair<Long, String>>, app: String): List<Pair<Long, Long?>> {
        val all = mutableListOf<Pair<Long, Long?>>()
        var since: Long? = null
        for ((at, line) in log) {
            val own = app in line
            when {
                ENTERING in line && own -> since = since ?: at
                (LEAVING in line && own) || (ENTERING in line && !own) -> {
                    since?.let { all += it to at }
                    since = null
                }
            }
        }
        since?.let { all += it to null }
        return all
    }

    /** The focus lines for a failure text: times from [from], and only whose window it was. */
    fun describe(log: List<Pair<Long, String>>, from: Long, app: String, page: String): String =
        log.filter { ENTERING in it.second || LEAVING in it.second }.joinToString(prefix = "focus=[", postfix = "]") { (at, line) ->
            val whose = if (app in line) "app" else if (page in line) "block page" else "other"
            "+${at - from} ${if (ENTERING in line) "entering" else "leaving"} $whose"
        }
}
