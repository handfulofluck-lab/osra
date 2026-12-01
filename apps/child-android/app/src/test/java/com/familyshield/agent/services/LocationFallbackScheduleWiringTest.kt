package com.familyshield.agent.services

import java.io.File
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1361 (Codex review): the four-hour floor must be counted from the last usable fix, not from a fixed
 * periodic tick — a tick at 3h59m used to skip and then wait until 8h.
 *
 * Mutant: going back to `PeriodicWorkRequestBuilder` / a constant delay reintroduces the eight-hour gap,
 * and these assertions fail. The timing itself is covered with a fake clock in
 * `LocationCadencePolicyTest`; this row only pins the wiring that uses it.
 */
class LocationFallbackScheduleWiringTest {

    private val worker = File(
        "src/main/java/com/familyshield/agent/services/LocationFallbackWorker.kt",
    ).readText()

    @Test
    fun `the next attempt is one-time work delayed from the last fix`() {
        assertTrue(worker.contains("OneTimeWorkRequestBuilder<LocationFallbackWorker>"))
        assertTrue(worker.contains("LocationCadencePolicy.delayUntilDue(lastFix"))
        assertFalse(worker.contains("PeriodicWorkRequestBuilder<LocationFallbackWorker>"))
    }

    @Test
    fun `a settled run re-arms itself`() {
        // Both DONE and GIVE_UP re-arm; a RETRY keeps WorkManager's backoff and re-arms when it settles.
        assertTrue(worker.contains("Outcome.DONE ->"))
        assertTrue(worker.contains("scheduleNext(applicationContext)"))
    }
}
