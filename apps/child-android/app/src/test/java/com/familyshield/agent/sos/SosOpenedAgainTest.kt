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

    @Test
    fun `after a dark screen SOS gets one second to be back, once`() {
        val dark = SosOpening()
        assertEquals("nothing was in front", 0L, dark.comesBackWithinMs(1_000L))
        dark.leftInTheDark()
        assertEquals(1_000L, dark.comesBackWithinMs(50_000L))
        assertEquals("asking again doesn't make it longer", 400L, dark.comesBackWithinMs(50_600L))
        assertEquals(0L, dark.comesBackWithinMs(51_000L))
        assertEquals("only once", 0L, dark.comesBackWithinMs(52_000L))
        dark.leftInTheDark()
        dark.started()
        assertEquals("it is back", 0L, dark.comesBackWithinMs(60_000L))
        dark.leftInTheDark()
        dark.closed()
        assertEquals("the child closed it", 0L, dark.comesBackWithinMs(70_000L))
        dark.leftInTheDark()
        assertEquals(1_000L, dark.comesBackWithinMs(80_000L))
        dark.endWaitAfterDark()
        assertEquals("something else is in front", 0L, dark.comesBackWithinMs(80_100L))
    }
}
