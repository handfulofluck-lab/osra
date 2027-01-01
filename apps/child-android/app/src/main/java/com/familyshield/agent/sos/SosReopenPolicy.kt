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

        /**
         * Restart a fresh 5-second countdown with Cancel when an already-started countdown's
         * deadline passed before the screen checked it, so a countdown that was started is never
         * lost and reopening never sends at once.
         */
        RESTART_COUNTDOWN,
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
            // Keep a running countdown without restarting or stopping it. If its deadline
            // already passed before the screen checked the clock, start five fresh seconds with
            // Cancel so a countdown that was started is never lost and nothing sends at once.
            val elapsed = nowElapsedMs - machineState.startedAtMs
            if (elapsed < countdownMs) Action.KEEP_CURRENT else Action.RESTART_COUNTDOWN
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
