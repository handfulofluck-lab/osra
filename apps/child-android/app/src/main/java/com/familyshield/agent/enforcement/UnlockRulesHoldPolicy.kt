package com.familyshield.agent.enforcement

/**
 * #2610 F (lead 8259396986, 31 Dec 20:19): an Unlock whose rules are not read yet (`rulesReady=false`) must not
 * close the Lock page first — the screen behind it (OSRA's own "My day") would show for a moment before bedtime is
 * raised when the rules arrive. The page is held until the rules are read, at most [HOLD_MS], then the rule mode
 * (bedtime) takes the same page over in place; when nothing still holds without the parent's Lock — or the rules
 * never came — the page is dismissed the way an Unlock dismisses it.
 *
 * The unlock decision itself is not changed: the bedtime suppression (#1445) is the one from the rules cached when
 * the unlock was handled, so late rules never suppress a bedtime (lead 8254016351 point 3).
 */
object UnlockRulesHoldPolicy {
    /** How long the shown Lock page may be kept while the rules are still unread. */
    const val HOLD_MS: Long = 2_000L

    /** Whether this unlock keeps the shown Lock page up until the rules are read. */
    fun hold(rulesReady: Boolean, lockPageShowing: Boolean): Boolean = !rulesReady && lockPageShowing

    enum class Outcome { RULE_MODE_TAKES_PAGE, DISMISS }

    /** What the held page becomes once the rules are read (no rule mode: dismissed). */
    fun outcome(ruleMode: String?): Outcome =
        if (ruleMode != null && LockEnforcementPolicy.isLockingMode(ruleMode)) Outcome.RULE_MODE_TAKES_PAGE else Outcome.DISMISS

    /** A Lock stored again while the page was held is the parent's newer word: the page stays as it is. */
    fun pageStays(manualLockStoredAgain: Boolean): Boolean = manualLockStoredAgain
}
