package com.familyshield.agent.security

import com.familyshield.agent.setup.AccessibilityBindingState

/**
 * #1706: pure, JVM-testable policy for distinguishing brief transient accessibility unbinds
 * (e.g., UiAutomation 1.7 s suspend, MIUI OneKeyClean 2.2 s restart, app replace 5.6 s) from a
 * real protection switch-off, and for emitting at most one "back on" recovery update per off/on pair.
 */
object AccessibilityRecoveryPolicy {

    /**
     * Grace window applied ONLY when Android's `Settings.Secure` still lists OSRA as enabled
     * (`ENABLED_BUT_NOT_BOUND`). Ten seconds absorbs all observed transient OS/OEM unbinds
     * (1.7 s UiAutomation, 2.2 s MIUI OneKeyClean, 5.6 s package replace) while still alerting
     * within 10 s for a genuine silent unbind (6x faster than the 60 s poll).
     */
    const val BRIEF_UNBIND_GRACE_SECONDS: Long = 10L
    const val BRIEF_UNBIND_GRACE_MS: Long = BRIEF_UNBIND_GRACE_SECONDS * 1_000L

    /**
     * Delay in seconds before `TamperAlertWorker` should alert after `onUnbind`, or `null` when
     * the service is already bound and no alert should be enqueued.
     *
     * - `DISABLED` (OS setting is already off): `0L` — real switch-off alerts immediately.
     * - `ENABLED_BUT_NOT_BOUND` (OS setting is still on): [BRIEF_UNBIND_GRACE_SECONDS] — wait and re-check.
     * - `ENABLED_AND_BOUND`: `null` — already bound, nothing to enqueue.
     */
    fun unbindAlertDelaySeconds(bindingState: AccessibilityBindingState): Long? = when (bindingState) {
        AccessibilityBindingState.DISABLED -> 0L
        AccessibilityBindingState.ENABLED_BUT_NOT_BOUND -> BRIEF_UNBIND_GRACE_SECONDS
        AccessibilityBindingState.ENABLED_AND_BOUND -> null
    }

    /** True when the alert was scheduled from an `ENABLED_BUT_NOT_BOUND` state and must re-check before POST. */
    fun requiresRecheckBeforeSend(bindingState: AccessibilityBindingState): Boolean =
        bindingState == AccessibilityBindingState.ENABLED_BUT_NOT_BOUND

    /**
     * Evaluated inside `TamperAlertWorker.doWork()` before recording off or POSTing `accessibility_off`.
     * Returns `true` to suppress the alert when a delayed transient-unbind check wakes up and finds
     * the service is already bound again.
     */
    fun shouldSuppressUnbindAlert(
        recheckBeforeSend: Boolean,
        runAttemptCount: Int,
        isServiceRunning: Boolean,
        bindingState: AccessibilityBindingState,
    ): Boolean = recheckBeforeSend &&
        runAttemptCount == 0 &&
        (isServiceRunning || bindingState == AccessibilityBindingState.ENABLED_AND_BOUND)

    /**
     * Evaluated inside `AccessibilityOffReceiver.checkOnce()` (60 s poll). A real switch-off
     * (`DISABLED`) never defers; an `ENABLED_BUT_NOT_BOUND` observation defers while inside the
     * [BRIEF_UNBIND_GRACE_MS] window so a poll ticking mid-rebind cannot fire a false positive.
     */
    fun shouldDeferPollUnbound(
        bindingState: AccessibilityBindingState,
        disabledAtMs: Long,
        nowMs: Long,
    ): Boolean {
        if (bindingState != AccessibilityBindingState.ENABLED_BUT_NOT_BOUND) return false
        if (disabledAtMs <= 0L) return true
        val elapsedMs = (nowMs - disabledAtMs).coerceAtLeast(0L)
        return elapsedMs < BRIEF_UNBIND_GRACE_MS
    }

    /**
     * Remaining grace delay (in whole seconds, rounded up) for a background recovery check observing
     * `ENABLED_BUT_NOT_BOUND`. Returns `0L` once [BRIEF_UNBIND_GRACE_MS] has elapsed.
     */
    fun remainingGraceSeconds(disabledAtMs: Long, nowMs: Long): Long {
        if (disabledAtMs <= 0L) return BRIEF_UNBIND_GRACE_SECONDS
        val elapsedMs = (nowMs - disabledAtMs).coerceAtLeast(0L)
        val remainingMs = (BRIEF_UNBIND_GRACE_MS - elapsedMs).coerceAtLeast(0L)
        return if (remainingMs == 0L) 0L else (remainingMs + 999L) / 1_000L
    }

    /**
     * True when `onServiceConnected()` should emit a "back on" recovery update to clear the parent's
     * accessibility-off status: only when paired and an off alert was actually reported for this episode.
     */
    fun shouldSendRestoredUpdate(paired: Boolean, reportedOffAtMs: Long): Boolean =
        paired && reportedOffAtMs > 0L

    /**
     * WorkManager throws `IllegalArgumentException` if `setExpedited` and `setInitialDelay` are
     * combined on the same `OneTimeWorkRequest`. Use expedited only when `initialDelaySeconds <= 0L`.
     */
    fun shouldUseExpeditedWork(initialDelaySeconds: Long): Boolean = initialDelaySeconds <= 0L
}
