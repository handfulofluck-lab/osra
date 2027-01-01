package com.familyshield.agent.sos

import android.app.PendingIntent
import android.os.Build
import com.familyshield.agent.sos.SosDeliveryProgress.Status
import com.familyshield.agent.sos.SosReopenPolicy.Action
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * Verifies every row of [SosReopenPolicy] and confirms [SosTileService] launches the plain
 * [SosActivity] intent without auto-start extras, including on two rapid taps.
 *
 * Mutants:
 * - Restarting a countdown on reopen from Idle/Cancelled -> [idle and cancelled reopen to fresh ready page] fails.
 * - Resetting or restarting a running countdown -> [running countdown stays active on reopen] fails.
 * - Sending immediately when a paused countdown's deadline already passed -> [expired paused countdown resets instead of sending at once] fails.
 * - Dropping the 2-minute window on unseen deliveries -> [unseen delivered alert resets after three minutes] fails.
 * - Ignoring the child having already seen "Alert sent" -> [seen delivered alert resets immediately even within one minute] fails.
 * - Dropping SENDING, QUEUED, or FAILED ("Try again") on reopen -> [sending, queued, and failed states stay on reopen without time limit] fails.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [Build.VERSION_CODES.UPSIDE_DOWN_CAKE])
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
    fun `expired paused countdown resets instead of sending at once`() {
        val counting = SosStateMachine.State.Counting(startedAtMs = 1_000L, remainingMs = 3_500L)
        assertEquals(
            Action.RESET_TO_READY,
            SosReopenPolicy.decide(
                machineState = counting,
                deliveryStatus = Status.SENDING,
                deliveredAtElapsedMs = null,
                deliveredSeenByChild = false,
                nowElapsedMs = 6_000L,
            ),
        )
        assertEquals(
            Action.RESET_TO_READY,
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

    @Test
    fun `quick settings tile launches plain SosActivity intent on two rapid taps`() {
        val launched = mutableListOf<PendingIntent>()
        val tile = Robolectric.buildService(RecordingSosTileService::class.java).create().get()
        tile.onPendingLaunch = { launched.add(it) }

        tile.onClick()
        tile.onClick()

        assertEquals("two rapid tile taps dispatch two launches to singleTask SosActivity", 2, launched.size)
        for (pi in launched) {
            val saved = shadowOf(pi).savedIntent
            assertNotNull(saved)
            assertEquals(SosActivity::class.java.name, saved.component?.className)
            assertFalse("tile launch must never carry EXTRA_DISMISS", saved.getBooleanExtra(SosActivity.EXTRA_DISMISS, false))
        }
    }
}

class RecordingSosTileService : SosTileService() {
    var onPendingLaunch: ((PendingIntent) -> Unit)? = null

    override fun startActivityAndCollapse(pendingIntent: PendingIntent) {
        onPendingLaunch?.invoke(pendingIntent)
    }
}
