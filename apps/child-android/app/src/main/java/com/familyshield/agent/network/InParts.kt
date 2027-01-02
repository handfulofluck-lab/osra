package com.familyshield.agent.network

import retrofit2.HttpException

/**
 * Sends waiting rows in requests of at most [max]. The server takes or refuses a request whole. A refused one is sent
 * again in halves until the row it cannot take is alone, and all others go on.
 *
 * A row refused alone is given up only when the server took another one in the same run. When it takes nothing at all,
 * the fault is not in the rows, and everything stays.
 */
internal class InParts<T>(
    private val max: Int,
    private val post: suspend (List<T>) -> Unit,
    /** These rows need no further try. */
    private val settle: suspend (List<T>) -> Unit,
    /** Asked right before each request. False ends the run, and the rest stays. */
    private val mayContinue: () -> Boolean = { true },
    /** Asked for each row right before its request. False leaves it out, and it is not settled. */
    private val mayGo: (T) -> Boolean = { true },
    /** Rows with different values never share a request. */
    private val together: (T) -> Any? = { null },
) {
    private var serverTakesRows = false
    private val refusedAlone = mutableListOf<T>()

    /** Returns false when rows were kept because the server takes none or [mayContinue] ended the run. Any other failure is thrown, and the rest stays. */
    suspend fun send(rows: List<T>): Boolean {
        val parts = ArrayDeque(rows.inRuns(together).flatMap { it.chunked(max) })
        while (parts.isNotEmpty()) {
            if (!mayContinue()) return false
            val part = parts.removeFirst().filter(mayGo)
            if (part.isEmpty()) continue
            try {
                post(part)
                settle(part)
                serverTakesRows = true
            } catch (e: HttpException) {
                if (e.code() !in REFUSED) throw e
                if (part.size > 1) {
                    val half = part.size / 2
                    parts.addFirst(part.drop(half))
                    parts.addFirst(part.take(half))
                } else {
                    refusedAlone += part
                }
            }
            if (serverTakesRows && refusedAlone.isNotEmpty()) {
                settle(refusedAlone.toList())
                refusedAlone.clear()
            } else if (refusedAlone.size >= GIVE_UP_AFTER) {
                return false
            }
        }
        return refusedAlone.isEmpty()
    }

    private companion object {
        /** The content is wrong or too large. Everything else (signing in, consent, a busy server) says nothing about a row. */
        val REFUSED = setOf(400, 413, 422)

        const val GIVE_UP_AFTER = 3
    }
}

/** Splits where the value of [key] changes. The order stays. */
internal fun <T> List<T>.inRuns(key: (T) -> Any?): List<List<T>> = fold(mutableListOf<MutableList<T>>()) { runs, row ->
    val last = runs.lastOrNull()
    if (last != null && key(last.last()) == key(row)) last += row else runs += mutableListOf(row)
    runs
}
