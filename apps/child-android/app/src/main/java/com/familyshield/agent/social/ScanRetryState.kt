package com.familyshield.agent.social

/**
 * #1900: what the scan queue remembers about tries that failed on the way (no connection, 5xx, 429, a reply
 * that does not line up). Such a try never counts against a row, so two things have to be limited here instead:
 *
 * - **the wait**: each failure in a row doubles the time a new line waits before it tries again, up to
 *   [MAX_WAIT_MS], so a busy chat on an offline phone does not wake the radio for every line;
 * - **one row the server always fails on**: after [FAULTS_BEFORE_ASIDE] server faults in a row the request's rows
 *   are set aside. They go last from then on, one per request, so the good ones among them still arrive and the bad
 *   one holds nobody up until its seven days end.
 *
 * In memory only: after a restart the queue simply learns it again. Not thread-safe; the queue's mutex guards it.
 */
internal class ScanRetryState {
    private var failures = 0
    private var notBeforeMs = 0L
    private var serverFaults = 0
    private val aside = LinkedHashSet<Long>()

    /** How many rows are set aside; the queue reads this many more, so they never hide the rows behind them. */
    val asideCount: Int get() = aside.size

    fun isAside(id: Long): Boolean = id in aside

    /** The next rows to send: the untroubled ones, oldest first, then those set aside, longest untried first. */
    fun <R> order(rows: List<R>, limit: Int, id: (R) -> Long): List<R> {
        val byId = rows.associateBy(id)
        aside.retainAll(byId.keys)
        return (rows.filterNot { id(it) in aside } + aside.mapNotNull(byId::get)).take(limit)
    }

    /** The delay before the next automatic try: [normalMs], or the rest of the current wait when that is longer. */
    fun delayMs(normalMs: Long, nowElapsedMs: Long): Long = maxOf(normalMs, notBeforeMs - nowElapsedMs)

    /** The server took or refused these rows itself. */
    fun answered(ids: Collection<Long>) {
        if (ids.isEmpty()) return
        aside.removeAll(ids.toSet())
        failures = 0
        notBeforeMs = 0L
        serverFaults = 0
    }

    /** One request with [ids] failed on the way; [serverFault] when the server was reached and could not answer. */
    fun failed(ids: List<Long>, serverFault: Boolean, nowElapsedMs: Long) {
        if (ids.isNotEmpty() && ids.all { it in aside }) {
            // To the back of the line. Its failure says nothing about new lines, so they don't wait for it.
            aside.removeAll(ids.toSet())
            aside.addAll(ids)
            return
        }
        failures += 1
        notBeforeMs = nowElapsedMs + waitMs(failures)
        if (!serverFault) return
        serverFaults += 1
        if (serverFaults >= FAULTS_BEFORE_ASIDE) {
            aside.addAll(ids)
            serverFaults = 0
        }
    }

    /** The connection is back: the next line must not wait out what the outage built up. */
    fun reconnected() {
        failures = 0
        notBeforeMs = 0L
    }

    fun reset() {
        reconnected()
        serverFaults = 0
        aside.clear()
    }

    companion object {
        const val FIRST_WAIT_MS: Long = 2_000L
        const val MAX_WAIT_MS: Long = 60_000L
        const val FAULTS_BEFORE_ASIDE: Int = 3

        /** 2, 4, 8, 16, 32, then 60 s. */
        fun waitMs(failuresInARow: Int): Long =
            minOf(FIRST_WAIT_MS shl (failuresInARow - 1).coerceIn(0, 5), MAX_WAIT_MS)
    }
}
