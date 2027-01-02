package com.familyshield.agent.data

import org.junit.Assert.assertEquals
import org.junit.Test

/** ADR-0099: what counts of the server's word on the plan. */
class HeardPlanTest {
    private fun heard(vararg answers: Pair<String?, Int?>) = answers.fold(HeardPlan()) { plan, (service, version) -> plan.after(service, version) }

    @Test
    fun `the highest number with running stays, whatever comes later`() {
        assertEquals(HeardPlan(false, 6), heard("running" to 6, "running" to 0, "running" to 4))
        assertEquals(HeardPlan(false, 0), heard("running" to 0))
    }

    @Test
    fun `a pause needs a higher number, an old answer changes nothing`() {
        assertEquals(HeardPlan(true, 4), heard("running" to 4, "paused" to 5))
        assertEquals(HeardPlan(false, 4), heard("running" to 4, "paused" to 4))
        assertEquals(HeardPlan(false, 6), heard("running" to 6, "paused" to 5))
        assertEquals(HeardPlan(false, 4), heard("running" to 4, "paused" to null))
        assertEquals("paused from the start", HeardPlan(true, null), heard("paused" to 1))
    }

    @Test
    fun `running always ends a pause, also with an older number`() {
        assertEquals(HeardPlan(false, 6), heard("running" to 4, "paused" to 5, "running" to 6))
        assertEquals(HeardPlan(false, 4), heard("running" to 4, "paused" to 5, "running" to 0))
    }

    @Test
    fun `a server that says nothing changes nothing`() {
        assertEquals(HeardPlan(), heard(null to null, "other" to 9))
        assertEquals(HeardPlan(true, 4), heard("running" to 4, "paused" to 5, null to null))
    }
}
