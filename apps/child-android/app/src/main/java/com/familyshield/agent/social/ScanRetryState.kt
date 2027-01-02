package com.familyshield.agent.social

import android.content.SharedPreferences

/**
 * #1900: what the scan queue remembers about tries that failed on the way (no connection, 5xx, 429, a reply
 * that does not line up). Such a try never counts against a row, so two things have to be limited here instead:
 *
 * - **the wait**: each failure in a row doubles the time before the next try, up to [MAX_WAIT_MS], so a busy chat on
 *   an offline phone does not wake the radio for every line. It holds for every way into the queue. When the server
 *   names a longer time (`Retry-After`), that counts, up to [MAX_SERVER_WAIT_MS];
 * - **one row the server always fails on**: after [FAULTS_BEFORE_ASIDE] server faults in a row the request's rows
 *   are set aside. They go last from then on, one per request, so the good ones among them still arrive and the bad
 *   one holds nobody up until its seven days end;
 * - **one row the server can't finish** (#1603): the server says so at once, so the request's rows are set aside at once and
 *   rest for the time it named. Everybody else goes on, and after the rest they go one per request.
 *
 * The wait is kept in [store], so an app that keeps restarting does not begin at two seconds each time. Its times are on
 * the [com.familyshield.agent.data.WaitingClock]. The rows set aside are in memory only: after a restart the queue
 * learns them again. Not thread-safe; the queue's mutex guards it.
 */
internal class ScanRetryState(private val store: SharedPreferences? = null) {
    private var failures = store?.getInt(KEY_FAILURES, 0) ?: 0
    private var notBeforeMs = store?.getLong(KEY_NOT_BEFORE, 0L) ?: 0L
    private var serverNotBeforeMs = store?.getLong(KEY_SERVER_NOT_BEFORE, 0L) ?: 0L
    private var serverFaults = 0
    private val aside = LinkedHashSet<Long>()

    /** Rows the server could not finish, and until when they rest. */
    private val restingUntil = HashMap<Long, Long>()

    /** Those of them that had no request of their own yet. Only for them is a timer worth it: most were fine. */
    private val notYetAlone = HashSet<Long>()

    /** How many rows are set aside; the queue reads this many more, so they never hide the rows behind them. */
    val asideCount: Int get() = aside.size

    fun isAside(id: Long): Boolean = id in aside

    /** The next rows to send: the untroubled ones, oldest first, then those set aside, longest untried first. */
    fun <R> order(rows: List<R>, limit: Int, id: (R) -> Long): List<R> {
        val byId = rows.associateBy(id)
        aside.retainAll(byId.keys)
        restingUntil.keys.retainAll(byId.keys)
        notYetAlone.retainAll(byId.keys)
        return (rows.filterNot { id(it) in aside } + aside.mapNotNull(byId::get)).take(limit)
    }

    /** The rest of the current wait, 0 when the queue may send. */
    fun restMs(nowMs: Long): Long = maxOf(
        (notBeforeMs - nowMs).coerceIn(0L, MAX_WAIT_MS),
        (serverNotBeforeMs - nowMs).coerceIn(0L, MAX_SERVER_WAIT_MS),
    )

    /** The delay before the next automatic try: [normalMs], or the rest of the current wait when that is longer. */
    fun delayMs(normalMs: Long, nowMs: Long): Long = maxOf(normalMs, restMs(nowMs))

    /** The server took or refused these rows itself. */
    fun answered(ids: Collection<Long>) {
        if (ids.isEmpty()) return
        aside.removeAll(ids.toSet())
        restingUntil.keys.removeAll(ids.toSet())
        notYetAlone.removeAll(ids.toSet())
        serverFaults = 0
        endWait(alsoServers = true)
    }

    /**
     * One request with [ids] failed on the way; [serverFault] when the server was reached and could not answer.
     * [retryAfterMs] is the time the server asked for, if it did.
     */
    fun failed(ids: List<Long>, serverFault: Boolean, nowMs: Long, retryAfterMs: Long? = null) {
        val rowsAside = ids.isNotEmpty() && ids.all { it in aside }
        if (rowsAside) {
            // To the back of the line.
            aside.removeAll(ids.toSet())
            aside.addAll(ids)
        }
        // A server fault at rows set aside is about them alone, so new lines don't wait for it. No connection, a server that
        // is too busy and a time it names are about every line.
        val aboutRowsOnly = rowsAside && serverFault
        if (!aboutRowsOnly) {
            failures += 1
            notBeforeMs = nowMs + waitMs(failures)
        }
        if (retryAfterMs != null) serverNotBeforeMs = nowMs + retryAfterMs.coerceIn(0L, MAX_SERVER_WAIT_MS)
        if (!aboutRowsOnly || retryAfterMs != null) save()
        if (rowsAside || !serverFault) return
        serverFaults += 1
        if (serverFaults >= FAULTS_BEFORE_ASIDE) {
            aside.addAll(ids)
            serverFaults = 0
        }
    }

    /**
     * The server could not finish an item among [ids]: they rest [afterMs] and then go one per request. The others may go on,
     * unless it [gaveUp] on several requests in a row: then the server is in trouble, and everybody waits.
     */
    fun unfinished(ids: List<Long>, nowMs: Long, afterMs: Long?, gaveUp: Boolean) {
        val until = nowMs + (afterMs ?: UNFINISHED_REST_MS).coerceIn(0L, MAX_SERVER_WAIT_MS)
        for (id in ids) {
            if (aside.remove(id)) notYetAlone.remove(id) else notYetAlone += id
            aside += id
            restingUntil[id] = until
        }
        if (!gaveUp) return
        failures += 1
        notBeforeMs = nowMs + waitMs(failures)
        save()
    }

    fun isResting(id: Long, nowMs: Long): Boolean = (restingUntil[id] ?: nowMs) > nowMs

    /** When the first row that had no request of its own yet may have one, or null when there is none. */
    fun firstAloneMs(nowMs: Long): Long? = notYetAlone.mapNotNull(restingUntil::get).minOrNull()?.let { maxOf(it - nowMs, 0L) }

    /** The connection is back: the next line must not wait out what the outage built up. A time the server named stays. */
    fun reconnected() = endWait(alsoServers = false)

    fun reset() {
        endWait(alsoServers = true)
        serverFaults = 0
        aside.clear()
        restingUntil.clear()
        notYetAlone.clear()
    }

    private fun endWait(alsoServers: Boolean) {
        if (failures == 0 && notBeforeMs == 0L && (!alsoServers || serverNotBeforeMs == 0L)) return
        failures = 0
        notBeforeMs = 0L
        if (alsoServers) serverNotBeforeMs = 0L
        save()
    }

    private fun save() {
        store?.edit()?.putInt(KEY_FAILURES, failures)?.putLong(KEY_NOT_BEFORE, notBeforeMs)
            ?.putLong(KEY_SERVER_NOT_BEFORE, serverNotBeforeMs)?.apply()
    }

    companion object {
        const val FIRST_WAIT_MS: Long = 2_000L
        const val MAX_WAIT_MS: Long = 60_000L

        /** No longer than the sweep's rhythm, whatever the server names. */
        const val MAX_SERVER_WAIT_MS: Long = 15L * 60 * 1000

        /** What the server names today, for an answer without it. */
        const val UNFINISHED_REST_MS: Long = 30_000L
        const val STORE_NAME: String = "scan_retry"
        private const val KEY_FAILURES = "failures"
        private const val KEY_NOT_BEFORE = "not_before"
        private const val KEY_SERVER_NOT_BEFORE = "server_not_before"
        const val FAULTS_BEFORE_ASIDE: Int = 3

        /** 2, 4, 8, 16, 32, then 60 s. */
        fun waitMs(failuresInARow: Int): Long =
            minOf(FIRST_WAIT_MS shl (failuresInARow - 1).coerceIn(0, 5), MAX_WAIT_MS)

        /** The `Retry-After` of a failed request in milliseconds. Only seconds are read, no date: the phone's may be wrong. */
        fun retryAfterMs(e: Throwable): Long? = (e as? retrofit2.HttpException)?.response()?.headers()?.get("Retry-After")
            ?.trim()?.toLongOrNull()?.takeIf { it > 0 }?.coerceAtMost(MAX_SERVER_WAIT_MS / 1000)?.times(1000)
    }
}
