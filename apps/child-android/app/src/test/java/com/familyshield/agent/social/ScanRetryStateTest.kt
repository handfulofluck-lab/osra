package com.familyshield.agent.social

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** #1900: the pure rules behind a chat queue that no longer counts tries that fail on the way. */
class ScanRetryStateTest {

    @Test
    fun `the wait doubles from two seconds and stays at sixty`() {
        assertEquals(
            listOf(2_000L, 4_000L, 8_000L, 16_000L, 32_000L, 60_000L, 60_000L),
            (1..7).map(ScanRetryState::waitMs),
        )
        assertEquals(60_000L, ScanRetryState.waitMs(1_000))
    }

    @Test
    fun `a new line waits out the rest of the wait, never less than its normal delay`() {
        val state = ScanRetryState()
        assertEquals(500L, state.delayMs(500L, 0L))
        repeat(2) { state.failed(listOf(1L), serverFault = false, nowMs = 10_000L) }
        assertEquals(4_000L, state.delayMs(500L, 10_000L))
        assertEquals(1_000L, state.delayMs(500L, 13_000L))
        assertEquals(3_000L, state.delayMs(3_000L, 13_000L))
        state.reconnected()
        assertEquals(500L, state.delayMs(500L, 10_000L))
    }

    @Test
    fun `an answer ends the wait`() {
        val state = ScanRetryState()
        repeat(4) { state.failed(listOf(1L), serverFault = false, nowMs = 0L) }
        state.answered(listOf(2L))
        assertEquals(500L, state.delayMs(500L, 0L))
        state.failed(listOf(1L), serverFault = false, nowMs = 0L)
        assertEquals(2_000L, state.delayMs(500L, 0L))
    }

    @Test
    fun `only repeated server faults set rows aside, a missing connection never does`() {
        val state = ScanRetryState()
        repeat(20) { state.failed(listOf(1L, 2L), serverFault = false, nowMs = 0L) }
        assertEquals(0, state.asideCount)
        repeat(2) { state.failed(listOf(1L, 2L), serverFault = true, nowMs = 0L) }
        assertFalse(state.isAside(1L))
        state.failed(listOf(1L, 2L), serverFault = true, nowMs = 0L)
        assertTrue(state.isAside(1L) && state.isAside(2L))
        assertEquals(listOf(3L, 4L, 1L, 2L), state.order(listOf(1L, 2L, 3L, 4L), 50) { it })
        assertEquals("a full flush of good rows goes first", listOf(3L, 4L), state.order(listOf(1L, 2L, 3L, 4L), 2) { it })
    }

    @Test
    fun `a row set aside goes to the back when it fails again and does not slow new lines`() {
        val state = ScanRetryState()
        repeat(3) { state.failed(listOf(1L, 2L, 3L), serverFault = true, nowMs = 0L) }
        state.answered(listOf(9L))
        state.failed(listOf(1L), serverFault = true, nowMs = 0L)
        assertEquals(listOf(2L, 3L, 1L), state.order(listOf(1L, 2L, 3L), 50) { it })
        assertEquals(500L, state.delayMs(500L, 0L))
    }

    /** Codex's finding in the review of #2413. Mutant: return before the waits, as before, and ten calls make ten requests. */
    @Test
    fun `at a row set aside only its own server fault brings no wait`() {
        // Server fault or not, the time the server names, and the wait after it.
        for ((serverFault, named, waits) in listOf(
            Triple(true, null, 0L), Triple(true, 120_000L, 120_000L), Triple(true, 1_000L, 1_000L),
            Triple(false, 120_000L, 120_000L), Triple(false, null, 2_000L),
        )) {
            val state = ScanRetryState()
            repeat(3) { state.failed(listOf(1L, 2L), serverFault = true, nowMs = 0L) }
            state.answered(listOf(9L))
            state.failed(listOf(1L), serverFault, nowMs = 14_000L, retryAfterMs = named)
            assertEquals("$serverFault $named", waits, state.restMs(14_000L))
            assertEquals("to the back in every case", listOf(2L, 1L), state.order(listOf(1L, 2L), 50) { it })
        }
    }

    /** Mutant: count only the first one, and an offline phone asks every two seconds for its rows set aside. */
    @Test
    fun `without a connection the wait grows also at rows set aside`() {
        val state = ScanRetryState()
        repeat(3) { state.failed(listOf(1L), serverFault = true, nowMs = 0L) }
        state.answered(listOf(9L))
        val waits = (1..3).map { state.failed(listOf(1L), serverFault = false, nowMs = 0L); state.restMs(0L) }
        assertEquals(listOf(2_000L, 4_000L, 8_000L), waits)
    }

    @Test
    fun `rows that are gone are forgotten`() {
        val state = ScanRetryState()
        repeat(3) { state.failed(listOf(1L, 2L), serverFault = true, nowMs = 0L) }
        assertEquals(listOf(2L), state.order(listOf(2L), 50) { it })
        assertEquals(1, state.asideCount)
        state.reset()
        assertEquals(0, state.asideCount)
    }

    @Test
    fun `the network that was already there is not a reconnect`() {
        val online = ReconnectEdge(current = "wifi", validated = true)
        assertFalse(online.available("wifi"))
        assertFalse(online.validated("wifi", true))
        assertTrue("another network is", online.available("mobile"))
        assertTrue("and once more when it reaches the internet", online.validated("mobile", true))
        assertFalse("but not at every later report", online.validated("mobile", true))
    }

    @Test
    fun `a lost network that returns is a reconnect, and so is one that gains internet`() {
        val offline = ReconnectEdge<String>(current = null, validated = false)
        assertTrue(offline.available("wifi"))
        offline.lost("wifi")
        assertTrue(offline.available("wifi"))
        assertFalse(offline.validated("wifi", false))
        assertTrue(offline.validated("wifi", true))
        offline.lost("other")
        assertFalse("losing another network changes nothing", offline.available("wifi"))
    }

    @Test
    fun `only a refusal by the server counts against a row`() {
        assertEquals(listOf(400, 403, 404, 413, 422), listOf(400, 401, 403, 404, 408, 413, 422, 428, 429, 500, 503).filter(ScanQueuePolicy::isRefusal))
    }
}
