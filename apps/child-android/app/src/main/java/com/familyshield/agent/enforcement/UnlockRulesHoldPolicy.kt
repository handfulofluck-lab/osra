package com.familyshield.agent.enforcement

/**
 * #2610 F (lead 8259396986, 31 Dec 20:19): an Unlock whose rules are not read yet (`rulesReady=false`) must not
 * close the Lock page first — the screen behind it (OSRA's own "My day") would show for a moment before bedtime is
 * raised when the rules arrive. The page is held until the rules are read, at most [HOLD_MS]; the completion then
 * acts **in place** on the page that is still in front ([mayCompleteInPlace]): the page re-reads the stored state,
 * so bedtime redraws the same page and nothing holding finishes it. Nothing is launched and no task is brought to
 * the front (Codex 8261322483 point 1): a page paused for the dialer or SOS, or stopped behind the phone's own
 * keyguard, is left alone and decides on return through its own `onResume` check.
 *
 * The unlock decision itself is not changed: the bedtime suppression (#1445) is the one from the rules cached when
 * the unlock was handled, so late rules never suppress a bedtime (lead 8254016351 point 3).
 */
object UnlockRulesHoldPolicy {
    private data class Pending(val token: Long, val expiresAtMs: Long)

    @Volatile
    private var pending: Pending? = null

    /** How long the shown Lock page may be kept while the rules are still unread. */
    const val HOLD_MS: Long = 2_000L

    /** Starts the one process-wide wait, bounded from the Unlock by the running clock. */
    @Synchronized
    fun begin(token: Long, startedAtMs: Long) {
        pending = Pending(token, startedAtMs + HOLD_MS)
    }

    /** The completion alone ends its own wait; a stale completion cannot clear a newer one. */
    @Synchronized
    fun complete(token: Long) {
        if (pending?.token == token) pending = null
    }

    /** A newer Lock or an ordinary lift supersedes the wait at once. */
    @Synchronized
    fun cancel() {
        pending = null
    }

    /** True only while an accepted Unlock is waiting for rules and its running-clock bound has not passed. */
    @Synchronized
    fun isWaiting(nowMs: Long = android.os.SystemClock.elapsedRealtime()): Boolean =
        pending?.let { nowMs < it.expiresAtMs } == true

    /** Whether this unlock keeps the shown Lock page up until the rules are read. */
    fun hold(rulesReady: Boolean, lockPageShowing: Boolean): Boolean = !rulesReady && lockPageShowing

    /**
     * Whether the held Unlock may complete now: only on the page still in front (resumed), never while the
     * phone's own lock screen is in front and never on a page that merely counts as showing between onPause and
     * onStop (LockActivity.isShowing stays true through that transition).
     */
    fun mayCompleteInPlace(pageResumed: Boolean, keyguardLocked: Boolean): Boolean = pageResumed && !keyguardLocked

    /** A Lock stored again while the page was held (or a newer accepted lift) is the parent's newer word. */
    fun pageStays(manualLockStoredAgain: Boolean): Boolean = manualLockStoredAgain

    /**
     * Fixed word for the A33 log line: the rules being read and the rule mode are reported apart (Ahmed
     * 8261335485) — `unread` is the hold bound reached with no rules, `error` is a failed evaluation with the
     * rules read, otherwise the rule mode itself (`none`, `bedtime`, …).
     */
    fun modeWord(rulesRead: Boolean, ruleMode: String?, evaluationFailed: Boolean): String = when {
        !rulesRead -> "unread"
        evaluationFailed || ruleMode == null -> "error"
        else -> ruleMode
    }
}
