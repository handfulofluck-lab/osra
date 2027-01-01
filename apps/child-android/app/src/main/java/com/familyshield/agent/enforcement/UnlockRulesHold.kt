package com.familyshield.agent.enforcement

import android.os.SystemClock

/**
 * #2610 F2 (lead 8263604985; Ahmed 8263878665): the one process-scoped place that says "an Unlock is waiting for
 * the rules", set at the start of [com.familyshield.agent.commands.CommandDispatcher]'s hold and cleared only by
 * that wait's own completion (the hold's token rule: a stale completion or a second Unlock never clears the newer
 * wait). While it reads true:
 * - `LockActivity.onResume()` does not finish the page when the effective mode comes back none (unread rules read
 *   as none), and
 * - `AccessibilityMonitorService.dismissLateLiftedLock()` returns before it reads the rule mode (the server's
 *   "lifted" answer arriving before the rules must not close the page either).
 * The completion alone decides (bedtime redraws the page; nothing holding finishes it). The limit is the running
 * clock ([UnlockRulesHoldPolicy.HOLD_MS] from the Unlock), so a wait that dies reads false at the bound by itself.
 */
object UnlockRulesHold {
    @Volatile
    private var deadlineElapsedMs: Long = 0L

    /** Starts or renews the wait: until [UnlockRulesHoldPolicy.HOLD_MS] after [nowElapsedMs]. */
    fun begin(nowElapsedMs: Long = SystemClock.elapsedRealtime()): Long {
        val deadline = UnlockRulesHoldPolicy.deadline(nowElapsedMs)
        deadlineElapsedMs = deadline
        return deadline
    }

    /** The wait's own completion ends it. */
    fun end() {
        deadlineElapsedMs = 0L
    }

    fun waiting(nowElapsedMs: Long = SystemClock.elapsedRealtime()): Boolean =
        UnlockRulesHoldPolicy.waiting(deadlineElapsedMs, nowElapsedMs)
}
