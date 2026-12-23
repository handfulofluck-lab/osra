package com.familyshield.agent.sos

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** SOS that was tapped and is not up is opened once more, and only once. */
class SosOpenedAgainTest {
    private val opening = SosOpening()
    private val due = 1_000L + SosOpening.REOPEN_AFTER_MS

    @Test
    fun `a screen that is not up is opened once for each tap`() {
        opening.asked(1_000L)
        assertEquals(SosOpening.Next.OPEN, opening.next(due, visible = false, busy = false))
        assertEquals("not a second time", SosOpening.Next.DONE, opening.next(due + 500L, visible = false, busy = false))
        assertTrue("the first tap still holds our screens back", opening.isOpening(due + 500L))
        opening.asked(20_000L)
        assertEquals("a new tap counts again", SosOpening.Next.OPEN, opening.next(22_000L, visible = false, busy = false))
    }

    @Test
    fun `a screen that Android removed after it started is opened again`() {
        opening.asked(1_000L)
        opening.started()
        assertEquals(SosOpening.Next.OPEN, opening.next(due, visible = false, busy = false))
    }

    @Test
    fun `a visible or closed screen is left alone`() {
        opening.asked(1_000L)
        assertEquals(SosOpening.Next.DONE, opening.next(due, visible = true, busy = false))
        opening.asked(1_000L)
        opening.closed()
        assertEquals(SosOpening.Next.DONE, opening.next(due, visible = false, busy = false))
    }

    @Test
    fun `it waits for a call and gives up ten seconds after the tap`() {
        opening.asked(1_000L)
        assertEquals(SosOpening.Next.LATER, opening.next(due, visible = false, busy = true))
        assertEquals(SosOpening.Next.OPEN, opening.next(due + 500L, visible = false, busy = false))
        opening.asked(1_000L)
        assertEquals(SosOpening.Next.DONE, opening.next(1_000L + SosOpening.OPEN_LIMIT_MS, visible = false, busy = false))
    }

    @Test
    fun `the countdown holds our screens back for ten seconds, and a cancel ends that`() {
        opening.counting(1_000L)
        assertTrue(opening.holdsForCountdown(1_000L + SosOpening.OPEN_LIMIT_MS - 1L))
        assertFalse(opening.holdsForCountdown(1_000L + SosOpening.OPEN_LIMIT_MS))
        opening.counting(1_000L)
        opening.closed()
        assertFalse(opening.holdsForCountdown(1_100L))
    }
}
