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
        assertTrue(worker.contains("LocationCadencePolicy.rearmDelayMs(lastFix"))
        assertFalse(worker.contains("PeriodicWorkRequestBuilder<LocationFallbackWorker>"))
    }

    @Test
    fun `a settled run re-arms itself without replacing the running work`() {
        // Hydrogen #1361: enqueueing with REPLACE from inside the same unique work is a self-cancellation,
        // and a zero-delay re-arm on a paused or given-up run would spin. Mutant: swapping APPEND_OR_REPLACE
        // back to REPLACE, or dropping the cooldown, fails this row.
        assertTrue(worker.contains("Outcome.UPLOADED, Outcome.NOT_DUE ->"))
        assertTrue(worker.contains("rearm(cooldown = true)"))
        assertTrue(worker.contains("ExistingWorkPolicy.APPEND_OR_REPLACE"))
        // REPLACE remains only on the external registration path, never inside doWork.
        assertTrue(worker.contains("fun scheduleNext(context: Context) = enqueueNext(context, ExistingWorkPolicy.REPLACE"))
    }

    @Test
    fun `paused consent and an unpaired device never collect`() {
        assertTrue(worker.contains("Outcome.PAUSED"))
        assertTrue(worker.contains("isSignAndUploadAllowedSync()"))
        assertTrue(worker.contains("SecurityException"))
    }
}
