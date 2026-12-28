package com.familyshield.agent.sos

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1507 (Codex review): a worker run may end only once the next link is durable. Faults caught: ending the run
 * before a slow enqueue completes, ending it with success when the enqueue failed (the SOS would have no pending
 * work), queueing a successor after delivery or refusal, and swallowing a cancellation.
 */
class SosQueueStepTest {

    @Test
    fun `a delayed enqueue is awaited before the run ends`() = runBlocking {
        val events = mutableListOf<String>()
        val next = SosQueueStep.afterAttempt(SosDeliveryPolicy.Outcome.RETRY) {
            events += "enqueue-start"
            delay(200)
            events += "enqueue-confirmed"
        }
        events += "run-ends"
        assertEquals(SosQueueStep.Next.DONE, next)
        assertEquals(listOf("enqueue-start", "enqueue-confirmed", "run-ends"), events)
    }

    @Test
    fun `a failed enqueue re-runs the same attempt instead of ending`() = runBlocking {
        val next = SosQueueStep.afterAttempt(SosDeliveryPolicy.Outcome.RETRY) {
            delay(50)
            throw IllegalStateException("WorkManager database unavailable")
        }
        assertEquals(SosQueueStep.Next.RERUN_THIS_ATTEMPT, next)
    }

    @Test
    fun `delivery and refusal end the chain without queueing a successor`() = runBlocking {
        for (outcome in listOf(SosDeliveryPolicy.Outcome.DELIVERED, SosDeliveryPolicy.Outcome.REFUSED)) {
            var enqueued = false
            assertEquals(SosQueueStep.Next.DONE, SosQueueStep.afterAttempt(outcome) { enqueued = true })
            assertFalse("$outcome must not queue another attempt", enqueued)
        }
    }

    @Test
    fun `a cancellation during the enqueue is rethrown, not turned into a re-run`() = runBlocking {
        var rethrown = false
        try {
            SosQueueStep.afterAttempt(SosDeliveryPolicy.Outcome.RETRY) { throw CancellationException("stopped") }
        } catch (c: CancellationException) {
            rethrown = true
        }
        assertTrue(rethrown)
    }

    @Test
    fun `a 503 storm with one failed enqueue still ends in exactly one alert`() = runBlocking {
        // Server: 503 until 5 min. WorkManager refuses the enqueue once, at the third link.
        var now = SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS
        var retryIndex = 0
        var enqueueCalls = 0
        var stored = 0
        var reruns = 0
        var runs = 0
        while (SosDeliveryPolicy.shouldKeepRetrying(now, 0L)) {
            // A step that reports DONE without queueing the next link would leave `now` unchanged: fail, don't spin.
            runs += 1
            assertTrue("bounded number of runs ($runs)", runs < 100)
            val code = if (now < 5 * 60_000L) 503 else 200
            if (code == 200) stored += 1
            val outcome = SosDeliveryPolicy.outcome(if (code == 200) null else code, delivered = code == 200)
            var nextAt = now
            val next = SosQueueStep.afterAttempt(outcome) {
                enqueueCalls += 1
                if (enqueueCalls == 3) throw IllegalStateException("enqueue failed")
                nextAt = now + SosDeliveryPolicy.persistentDelayMs(retryIndex, now, jitter = 0.0)
            }
            if (outcome != SosDeliveryPolicy.Outcome.RETRY) break
            when (next) {
                SosQueueStep.Next.DONE -> { now = nextAt; retryIndex += 1 }
                // WorkManager re-runs the same attempt after the 10 s linear backoff.
                SosQueueStep.Next.RERUN_THIS_ATTEMPT -> { now += SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS; reruns += 1 }
            }
        }
        assertEquals(1, stored)
        assertEquals(1, reruns)
    }
}
