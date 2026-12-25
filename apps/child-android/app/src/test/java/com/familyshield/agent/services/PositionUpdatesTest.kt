package com.familyshield.agent.services

import org.junit.Assert.assertEquals
import org.junit.Test

/** #2166 review: when the service asks Android for position updates, and when it must not. */
class PositionUpdatesTest {

    private data class Request(val askedIn: CollectionPeriod, val intervalMs: Long)

    private var period: CollectionPeriod? = CollectionPeriod("pairing-1", 0)
    private var permitted = true
    private var asked = 0
    private var running = listOf<Request>()

    private val updates = PositionUpdates(
        period = { period },
        request = { askedIn, intervalMs ->
            if (!permitted) {
                null
            } else {
                val request = Request(askedIn, intervalMs)
                asked++
                running = running + request
                { running = running - request }
            }
        },
        intervalMs = REST,
    )

    /** Ahmed's and the lead's row. Mutant: look at `stopped` in `check` only, and the change of interval asks anew. */
    @Test
    fun `after the service stopped, a late position starts nothing`() {
        updates.start()
        updates.stop()
        assertEquals(emptyList<Request>(), running)
        updates.check() // the same period
        period = CollectionPeriod("pairing-2", 0)
        updates.check() // a new one
        updates.start(MOVING) // a position that changes the interval
        assertEquals(1, asked)
        assertEquals(emptyList<Request>(), running)
    }

    /** Codex's row. Mutants: ask without a period; keep the running subscription through the pause. */
    @Test
    fun `nothing is asked for while paused, and once when consent is back`() {
        period = null
        updates.start()
        updates.check()
        updates.start(MOVING)
        assertEquals(0, asked)
        period = CollectionPeriod("pairing-1", 1)
        repeat(3) { updates.check() }
        assertEquals(listOf(Request(period!!, MOVING)), running)
        assertEquals(1, asked)
        period = null
        updates.check()
        assertEquals(emptyList<Request>(), running)
        assertEquals(1, asked)
    }

    /** Mutant: ask without ending the old one, and two subscriptions run side by side. */
    @Test
    fun `another period or interval replaces the running subscription`() {
        updates.start()
        period = CollectionPeriod("pairing-1", 1)
        updates.check()
        assertEquals(listOf(Request(period!!, REST)), running)
        updates.start(MOVING)
        assertEquals(listOf(Request(period!!, MOVING)), running)
        updates.start()
        assertEquals(listOf(Request(period!!, MOVING)), running)
    }

    /** Mutant: count a refused request as running, and the permission given later is never used. */
    @Test
    fun `without the permission it tries again at the next check`() {
        permitted = false
        updates.start()
        permitted = true
        updates.check()
        assertEquals(1, running.size)
    }

    private companion object {
        const val REST = 300_000L
        const val MOVING = 30_000L
    }
}
