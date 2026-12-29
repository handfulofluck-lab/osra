package com.familyshield.agent.enforcement

import com.familyshield.agent.data.RuleRepository.Decision

/**
 * Issue #671: may the block screen take itself down?
 *
 * `BlockActivity` used to stay up until the child pressed "Exit to Home screen", so a screen the child
 * left with Home was still there behind the next agent screen — the ring, or the keyguard. On the Flip4
 * (scenario run 1, #665) the child read "This app is blocked by your parent · Calculator" at 19:10Z,
 * seven minutes after the parent lifted the block at 19:04Z, on the `BlockActivity` record from 19:03Z.
 *
 * The answer this policy gives is **the same walk that raised the screen** (`RuleRepository.verdict`),
 * asked again for the package the screen is showing. Two directions are wrong in different ways, so the
 * rule is deliberately narrow:
 *
 * - **FINISH only for [Decision.ALLOW].** A time limit that is still reached is a block with another
 *   name; a policy written as "not BLOCK" would hand back an app whose limit is used up.
 * - **KEEP for everything else, including every "I do not know".** `RuleRepository.decideWithReason`
 *   answers BLOCK when the phone is paired and nothing is cached (AND-03), and the screen keeps that
 *   answer. A re-check that fails open would unblock an app the parent blocked — worse than #671.
 *
 * A **stale** snapshot reads the same way: the re-check consults the rules the phone holds, so a
 * parent's unblock that has not synced yet still answers BLOCK and the screen stays up until the next
 * FCM/poll sync lands. The screen can outlive an unblock by one sync interval; it can never come down
 * on a guess.
 *
 * A [packageId] that is blank is refused before the decision is read: the screen does not know what it
 * is blocking, so there is nothing to re-check and nothing that justifies taking it down.
 */
object BlockRecheckPolicy {

    /** What [BlockActivity] does with the answer it gets on resume or on stop. */
    enum class Action {
        /** Keep the screen: the app is still blocked, or the rules cannot say it is not. */
        KEEP,

        /** Take the screen down: the current rules allow the app. */
        FINISH,
    }

    /** What [BlockActivity] does on initial launch (`onCreate`) or `singleTask` reuse (`onNewIntent`). */
    enum class LaunchAction {
        /** Take the screen down immediately without recording or reporting a blocked attempt. */
        FINISH_SILENTLY,

        /** Keep the screen up, but do not record or report an `app_blocked` attempt. */
        KEEP_WITHOUT_REPORT,

        /** Keep the screen up; report the attempt only if the first rules block the app too (#2133). */
        KEEP_UNTIL_FIRST_RULES,

        /** Keep the screen up and record/report the blocked attempt (`#830` / `#836`). */
        KEEP_AND_REPORT,
    }

    fun decide(packageId: String, decision: Decision): Action = when {
        packageId.isBlank() -> Action.KEEP
        decision == Decision.ALLOW -> Action.FINISH
        else -> Action.KEEP
    }

    /**
     * Launch/relaunch gate evaluated before `reportBlockedAttempt`.
     *
     * A relaunch whose app is already allowed (or whose filter-loss/pairing/consent state no longer
     * warrants a block) finishes immediately without incrementing the attempt counter or notifying
     * the parent. Blank packages remain fail-closed (`KEEP_WITHOUT_REPORT`) without emitting an
     * empty-package alert.
     *
     * #2133: until the first rules are here ([noRulesYet]) every app is blocked and no parent chose that,
     * so nothing is reported yet. The block itself is the same.
     */
    fun onLaunch(
        packageId: String,
        isFilterRecovery: Boolean,
        paired: Boolean,
        consentPaused: Boolean,
        filterLost: Boolean,
        decision: Decision,
        noRulesYet: Boolean,
    ): LaunchAction {
        if (isFilterRecovery) {
            return if (filterLost) LaunchAction.KEEP_WITHOUT_REPORT else LaunchAction.FINISH_SILENTLY
        }
        if (!paired || consentPaused) return LaunchAction.FINISH_SILENTLY
        if (packageId.isBlank()) return LaunchAction.KEEP_WITHOUT_REPORT
        return when {
            decide(packageId, decision) == Action.FINISH -> LaunchAction.FINISH_SILENTLY
            noRulesYet -> LaunchAction.KEEP_UNTIL_FIRST_RULES
            else -> LaunchAction.KEEP_AND_REPORT
        }
    }
}
