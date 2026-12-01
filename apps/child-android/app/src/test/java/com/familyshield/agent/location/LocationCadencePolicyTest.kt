package com.familyshield.agent.location

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1357 (M6): "a location fix at least every 4 hours with no parent action".
 *
 * Mutant: drop the boundary to `<` and the exact-4-hours row fails; treat a null last fix as not due
 * and the fresh-install row fails.
 */
class LocationCadencePolicyTest {

    private val now = 1_764_400_000_000L

    @Test
    fun `a child that never uploaded a fix is due immediately`() {
        assertTrue(LocationCadencePolicy.isDue(lastFixAtMs = null, nowMs = now))
    }

    @Test
    fun `a fix three hours and fifty-nine minutes old is not due`() {
        assertFalse(
            LocationCadencePolicy.isDue(
                lastFixAtMs = now - LocationCadencePolicy.FOUR_HOURS_MS + 60_000L,
                nowMs = now,
            ),
        )
    }

    @Test
    fun `a fix exactly four hours old is due`() {
        assertTrue(
            LocationCadencePolicy.isDue(
                lastFixAtMs = now - LocationCadencePolicy.FOUR_HOURS_MS,
                nowMs = now,
            ),
        )
    }

    @Test
    fun `a fix older than four hours is due`() {
        assertTrue(
            LocationCadencePolicy.isDue(
                lastFixAtMs = now - LocationCadencePolicy.FOUR_HOURS_MS * 7,
                nowMs = now,
            ),
        )
    }

    // #1361 (Codex): a fixed periodic tick could land at 3h59m, skip, and not try again until 8h. The
    // schedule is therefore measured from the fix. Mutant: a constant FOUR_HOURS_MS delay reintroduces
    // the 8-hour gap, and the "wake one minute early" row fails.
    @Test
    fun `no fix yet means schedule with no delay`() {
        assertEquals(0L, LocationCadencePolicy.delayUntilDue(lastFixAtMs = null, nowMs = now))
    }

    @Test
    fun `a wake one minute before the boundary waits exactly a minute`() {
        assertEquals(
            60_000L,
            LocationCadencePolicy.delayUntilDue(
                lastFixAtMs = now - LocationCadencePolicy.FOUR_HOURS_MS + 60_000L,
                nowMs = now,
            ),
        )
    }

    @Test
    fun `a fix at the boundary is due now, never a negative delay`() {
        assertEquals(
            0L,
            LocationCadencePolicy.delayUntilDue(
                lastFixAtMs = now - LocationCadencePolicy.FOUR_HOURS_MS,
                nowMs = now,
            ),
        )
    }

    @Test
    fun `an overdue fix schedules immediately`() {
        assertEquals(
            0L,
            LocationCadencePolicy.delayUntilDue(
                lastFixAtMs = now - LocationCadencePolicy.FOUR_HOURS_MS * 2,
                nowMs = now,
            ),
        )
    }
}
