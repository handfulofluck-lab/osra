package com.familyshield.agent.sos

/**
 * Pure decision for what [SosActivity] shows when opened again while its single-task instance
 * is already alive (`onNewIntent`, non-dismiss intent), or when it resumes after an unseen
 * background delivery.
 *
 * Opening the page never starts a countdown and never sends immediately — only tapping the red
 * SOS button starts a countdown.
 */
internal object SosReopenPolicy {

    /**
     * An alert delivered while the SOS page was out of view is shown as "Alert sent" on reopen
     * only for this long by the running clock (`SystemClock.elapsedRealtime`); later reopenings
     * return to the fresh page with the red button so an old confirmation never greets a child in
     * a new emergency.
     */
    const val UNSEEN_SENT_WINDOW_MS: Long = 2 * 60_000L

    enum class Action {
        /** Return to the fresh page waiting for the red button (never starts a countdown). */
        RESET_TO_READY,

        /** Keep the current countdown, in-flight send, failed "Try again", or recent unseen "Alert sent". */
        KEEP_CURRENT,
    }

    fun decide(
        machineState: SosStateMachine.State,
        deliveryStatus: SosDeliveryProgress.Status,
        deliveredAtElapsedMs: Long?,
        deliveredSeenByChild: Boolean,
        nowElapsedMs: Long,
        countdownMs: Long = SosStateMachine.DEFAULT_COUNTDOWN_MS,
    ): Action = when (machineState) {
        SosStateMachine.State.Idle,
        SosStateMachine.State.Cancelled,
        -> Action.RESET_TO_READY

        is SosStateMachine.State.Counting -> {
            // Keep a genuinely running countdown without restarting or stopping it. If the
            // deadline already passed while the screen was paused without firing, reset to the
            // red button so reopening the page never sends at once without a chance to cancel.
            val elapsed = nowElapsedMs - machineState.startedAtMs
            if (elapsed in 0L until countdownMs) Action.KEEP_CURRENT else Action.RESET_TO_READY
        }

        SosStateMachine.State.Fired -> when (deliveryStatus) {
            SosDeliveryProgress.Status.SENDING,
            SosDeliveryProgress.Status.QUEUED,
            SosDeliveryProgress.Status.FAILED,
            -> Action.KEEP_CURRENT

            SosDeliveryProgress.Status.DELIVERED -> {
                if (deliveredSeenByChild || deliveredAtElapsedMs == null) {
                    Action.RESET_TO_READY
                } else {
                    val ageMs = nowElapsedMs - deliveredAtElapsedMs
                    if (ageMs in 0L..UNSEEN_SENT_WINDOW_MS) {
                        Action.KEEP_CURRENT
                    } else {
                        Action.RESET_TO_READY
                    }
                }
            }
        }
    }
}
