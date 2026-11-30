package com.familyshield.agent.location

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
}
