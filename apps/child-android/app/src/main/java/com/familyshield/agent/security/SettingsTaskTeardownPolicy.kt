package com.familyshield.agent.security

/**
 * #1717: pure policy for clearing a matched protected Settings / MIUI Security Center / installer
 * page out of its task when [TamperGuardTaskActivity] dismisses via `goHome()`.
 *
 * Without this, `goHome()` only backgrounds the Settings task with the protected page (such as
 * MIUI's `ApplicationsDetailsActivity` or One UI's `InstalledAppDetails`) still at the top of its
 * back stack. Opening an unrelated Settings screen later (e.g. Wi-Fi from Quick Settings) pushes
 * onto the same task, and pressing Back resurfaces the stale protected page, re-triggering the
 * guard and inflating `GuardAttemptWindow` from 1 attempt to 2-3.
 *
 * Design invariants:
 * - Only runs when `TamperGuardTaskActivity` (`guardGate = true`) dismisses via `goHome()` (never
 *   on a verified PIN, never on an in-app PIN gate, and never before the first guard opens so
 *   first-guard latency and #484 invariants stay untouched).
 * - Only runs for system tasks in [TamperScreenPolicy.SYSTEM_PACKAGES] (never launchers such as
 *   `com.miui.home`, and never in multi-window mode).
 * - Bounded by [MAX_BACK_STEPS] (3) and [MAX_TEARDOWN_MS] (900 ms), with a minimum
 *   [MIN_BACK_INTERVAL_MS] (120 ms) spacing between consecutive `GLOBAL_ACTION_BACK` calls so
 *   noisy accessibility events during an animation cannot double-press Back.
 * - While teardown is active, only suppresses re-guarding for the exact `targetPackage` inside
 *   [MAX_TEARDOWN_MS]; any other package, backward clock jump, or expired window fails closed.
 */
object SettingsTaskTeardownPolicy {
    const val MAX_BACK_STEPS: Int = 3
    const val MAX_TEARDOWN_MS: Long = 900L
    const val INITIAL_STEP_DELAY_MS: Long = 100L
    const val STEP_POLL_DELAY_MS: Long = 140L
    const val MIN_BACK_INTERVAL_MS: Long = 120L
    const val COVER_RELEASE_DELAY_MS: Long = 160L

    data class State(
        val targetPackage: String,
        val startedAtMs: Long,
        val stepsSent: Int = 0,
        val lastBackSentAtMs: Long = 0L,
    )

    enum class StepDecision {
        /** Waiting for our own guard activity to finish or for the previous BACK transition to settle. */
        WAIT,
        /** Protected screen is in front inside the target task; send `GLOBAL_ACTION_BACK`. */
        SEND_BACK,
        /** Protected screen is gone (or budget/timeout reached); send Home and drop the cover. */
        FINISH_HOME,
    }

    /** True only for a real system-task protection screen dismissed from a full-screen guard gate. */
    fun shouldStartTeardown(
        guardedScreen: TamperScreen,
        guardedPackage: String?,
        gateMultiWindow: Boolean = false,
    ): Boolean {
        if (gateMultiWindow) return false
        if (guardedScreen == TamperScreen.NONE || guardedScreen == TamperScreen.LAUNCHER_UNINSTALL) return false
        if (guardedPackage.isNullOrBlank()) return false
        return guardedPackage in TamperScreenPolicy.SYSTEM_PACKAGES
    }

    /**
     * Whether an accessibility event for [currentPackage] during an active teardown should be
     * suppressed from re-triggering the guard and incrementing `GuardAttemptWindow`.
     * Fails closed on null state, different package, backward clock jump, or expired window.
     */
    fun shouldSuppressGuard(
        state: State?,
        currentPackage: String?,
        nowMs: Long,
    ): Boolean {
        if (state == null || currentPackage.isNullOrBlank()) return false
        if (currentPackage != state.targetPackage) return false
        val elapsed = nowMs - state.startedAtMs
        return elapsed in 0L until MAX_TEARDOWN_MS
    }

    /**
     * Decides the next teardown action from the current foreground window and classification.
     *
     * @param activePackage current foreground package (may be null during window transition).
     * @param ownPackage OSRA's own package (while `TamperGuardTaskActivity` is still finishing).
     * @param hasRootNode whether `rootInActiveWindow` was readable for [activePackage].
     * @param classifiedScreen result of [TamperScreenPolicy.classify] when [activePackage] == targetPackage
     *        and [hasRootNode] is true; otherwise [TamperScreen.NONE].
     */
    fun nextStep(
        state: State,
        activePackage: String?,
        ownPackage: String,
        hasRootNode: Boolean,
        classifiedScreen: TamperScreen,
        nowMs: Long,
    ): StepDecision {
        val elapsed = nowMs - state.startedAtMs
        if (elapsed !in 0L until MAX_TEARDOWN_MS) return StepDecision.FINISH_HOME
        if (state.stepsSent >= MAX_BACK_STEPS) return StepDecision.FINISH_HOME

        // Still waiting for our own TamperGuardTaskActivity to finish out of the foreground,
        // or the window manager is mid-transition with no active package yet.
        if (activePackage.isNullOrBlank() || activePackage == ownPackage) {
            return StepDecision.WAIT
        }

        // Another app (e.g. Launcher / Home) already took focus -> protected page is gone.
        if (activePackage != state.targetPackage) {
            return StepDecision.FINISH_HOME
        }

        // Target package is in front, but accessibility root node is momentarily null mid-transition.
        if (!hasRootNode) {
            return StepDecision.WAIT
        }

        // Target package is now on a non-protected screen (e.g. Settings App List or Settings root).
        if (classifiedScreen == TamperScreen.NONE) {
            return StepDecision.FINISH_HOME
        }

        // Avoid double-sending BACK before the previous BACK transition has had a chance to pop the activity.
        if (state.lastBackSentAtMs > 0L && nowMs - state.lastBackSentAtMs in 0L until MIN_BACK_INTERVAL_MS) {
            return StepDecision.WAIT
        }

        return StepDecision.SEND_BACK
    }
}
