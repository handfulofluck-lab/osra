package com.familyshield.agent.sos

import com.familyshield.agent.sos.SosDeliveryProgress.Status
import com.familyshield.agent.sos.SosReopenPolicy.Action
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Pure-JVM verification of every row of [SosReopenPolicy].
 *
 * Mutants:
 * - Restarting a countdown on reopen from Idle/Cancelled -> [idle and cancelled reopen to fresh ready page] fails.
 * - Resetting or restarting a running countdown -> [running countdown stays active on reopen] fails.
 * - Losing a started countdown whose deadline passed before the screen checked it, or sending at once -> [expired paused countdown restarts a fresh countdown instead of losing SOS or sending at once] fails.
 * - Dropping the 2-minute window on unseen deliveries -> [unseen delivered alert resets after two minutes including at three minutes] fails.
 * - Ignoring the child having already seen "Alert sent" -> [seen delivered alert resets immediately even within one minute] fails.
 * - Dropping SENDING, QUEUED, or FAILED ("Try again") on reopen -> [sending, queued, and failed states stay on reopen without time limit] fails.
 */
class SosReopenPolicyTest {

    @Test
    fun `idle and cancelled reopen to fresh ready page`() {
        assertEquals(
            Action.RESET_TO_READY,
            SosReopenPolicy.decide(
                machineState = SosStateMachine.State.Idle,
                deliveryStatus = Status.SENDING,
                deliveredAtElapsedMs = null,
                deliveredSeenByChild = false,
                nowElapsedMs = 10_000L,
            ),
        )
        assertEquals(
            Action.RESET_TO_READY,
            SosReopenPolicy.decide(
                machineState = SosStateMachine.State.Cancelled,
                deliveryStatus = Status.SENDING,
                deliveredAtElapsedMs = null,
                deliveredSeenByChild = false,
                nowElapsedMs = 10_000L,
            ),
        )
    }

    @Test
    fun `running countdown stays active on reopen`() {
        val counting = SosStateMachine.State.Counting(startedAtMs = 1_000L, remainingMs = 3_500L)
        assertEquals(
            Action.KEEP_CURRENT,
            SosReopenPolicy.decide(
                machineState = counting,
                deliveryStatus = Status.SENDING,
                deliveredAtElapsedMs = null,
                deliveredSeenByChild = false,
                nowElapsedMs = 2_500L,
            ),
        )
        assertEquals(
            Action.KEEP_CURRENT,
            SosReopenPolicy.decide(
                machineState = counting,
                deliveryStatus = Status.SENDING,
                deliveredAtElapsedMs = null,
                deliveredSeenByChild = false,
                nowElapsedMs = 5_999L,
            ),
        )
    }

    @Test
    fun `expired paused countdown restarts a fresh countdown instead of losing SOS or sending at once`() {
        val counting = SosStateMachine.State.Counting(startedAtMs = 1_000L, remainingMs = 3_500L)
        assertEquals(
            Action.RESTART_COUNTDOWN,
            SosReopenPolicy.decide(
                machineState = counting,
                deliveryStatus = Status.SENDING,
                deliveredAtElapsedMs = null,
                deliveredSeenByChild = false,
                nowElapsedMs = 6_000L,
            ),
        )
        assertEquals(
            Action.RESTART_COUNTDOWN,
            SosReopenPolicy.decide(
                machineState = counting,
                deliveryStatus = Status.SENDING,
                deliveredAtElapsedMs = null,
                deliveredSeenByChild = false,
                nowElapsedMs = 30_000L,
            ),
        )
    }

    @Test
    fun `unseen delivered alert stays within two minutes including at one minute`() {
        val deliveredAt = 50_000L
        for (ageMs in listOf(0L, 60_000L, SosReopenPolicy.UNSEEN_SENT_WINDOW_MS)) {
            assertEquals(
                "ageMs=$ageMs must show Alert sent",
                Action.KEEP_CURRENT,
                SosReopenPolicy.decide(
                    machineState = SosStateMachine.State.Fired,
                    deliveryStatus = Status.DELIVERED,
                    deliveredAtElapsedMs = deliveredAt,
                    deliveredSeenByChild = false,
                    nowElapsedMs = deliveredAt + ageMs,
                ),
            )
        }
    }

    @Test
    fun `unseen delivered alert resets after two minutes including at three minutes`() {
        val deliveredAt = 50_000L
        for (ageMs in listOf(SosReopenPolicy.UNSEEN_SENT_WINDOW_MS + 1L, 3 * 60_000L, 60 * 60_000L)) {
            assertEquals(
                "ageMs=$ageMs must return to red button",
                Action.RESET_TO_READY,
                SosReopenPolicy.decide(
                    machineState = SosStateMachine.State.Fired,
                    deliveryStatus = Status.DELIVERED,
                    deliveredAtElapsedMs = deliveredAt,
                    deliveredSeenByChild = false,
                    nowElapsedMs = deliveredAt + ageMs,
                ),
            )
        }
    }

    @Test
    fun `seen delivered alert resets immediately even within one minute`() {
        val deliveredAt = 50_000L
        assertEquals(
            Action.RESET_TO_READY,
            SosReopenPolicy.decide(
                machineState = SosStateMachine.State.Fired,
                deliveryStatus = Status.DELIVERED,
                deliveredAtElapsedMs = deliveredAt,
                deliveredSeenByChild = true,
                nowElapsedMs = deliveredAt + 5_000L,
            ),
        )
    }

    @Test
    fun `unseen delivered alert without timestamp or with inverted clock fails safe to red button`() {
        assertEquals(
            Action.RESET_TO_READY,
            SosReopenPolicy.decide(
                machineState = SosStateMachine.State.Fired,
                deliveryStatus = Status.DELIVERED,
                deliveredAtElapsedMs = null,
                deliveredSeenByChild = false,
                nowElapsedMs = 60_000L,
            ),
        )
        assertEquals(
            Action.RESET_TO_READY,
            SosReopenPolicy.decide(
                machineState = SosStateMachine.State.Fired,
                deliveryStatus = Status.DELIVERED,
                deliveredAtElapsedMs = 60_000L,
                deliveredSeenByChild = false,
                nowElapsedMs = 59_999L,
            ),
        )
    }

    @Test
    fun `sending, queued, and failed states stay on reopen without time limit`() {
        val tenMinutesLater = 10 * 60_000L
        for (status in listOf(Status.SENDING, Status.QUEUED, Status.FAILED)) {
            assertEquals(
                "$status must stay on reopen even after 10 minutes",
                Action.KEEP_CURRENT,
                SosReopenPolicy.decide(
                    machineState = SosStateMachine.State.Fired,
                    deliveryStatus = status,
                    deliveredAtElapsedMs = null,
                    deliveredSeenByChild = false,
                    nowElapsedMs = tenMinutesLater,
                ),
            )
        }
    }
}
