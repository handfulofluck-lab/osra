package com.familyshield.agent.enforcement

import com.familyshield.agent.data.RuleRepository.Decision
import com.familyshield.agent.data.Verdict

/**
 * The blocked package found in one snapshot, the verdict that named it, and what [BlockRaisePolicy] said
 * to do. Issue #473: the verdict carries the window, so the screen is named from the same walk that made
 * the decision rather than from a second call.
 */
data class VisibleBlock(val pkg: String, val verdict: Verdict, val step: BlockRaise) {
    val decision: Decision get() = verdict.decision
}

/**
 * Issue #175: the service's per-event block step, kept free of Android types so the JVM suite can pin it.
 *
 * Every candidate from [EssentialPackages.blockCandidates] is evaluated in order; the first non-ALLOW
 * answer goes to [BlockRaisePolicy]. An essential package (dialer, emergency, launcher, our own app)
 * answers ALLOW in `RuleRepository.decide`, so it never reaches the policy.
 *
 * Home is masked on top of that: `GLOBAL_ACTION_HOME` is never sent while the **active** window is an
 * essential package. With the dialer in front and a blocked video in PiP, Home would throw a live call
 * to the home screen (Claude's note on #175); the cover and the block screen still deal with the video.
 */
object VisibleBlockStep {
    fun decide(
        snapshot: WindowSnapshot,
        active: String?,
        evaluate: (String) -> Verdict,
        isEssential: (String) -> Boolean,
        policy: BlockRaisePolicy,
        nowMs: Long,
        sosShowing: Boolean = false,
        elapsedMs: Long = nowMs,
        windowsReadAgain: Boolean = false,
        isExempt: (String) -> Boolean = { false },
    ): VisibleBlock? {
        for (pkg in EssentialPackages.blockCandidates(active, snapshot.windows)) {
            if (isExempt(pkg)) continue
            val verdict = evaluate(pkg)
            if (verdict.decision == Decision.ALLOW) continue
            if (sosShowing) {
                // #1852 (Claude review): while Child SOS is showing, never send Home or raise a
                // full-screen BlockActivity/backstop over SOS, and never consume the retry budget;
                // still return the blocked package so enforceVisibleBlocks keeps pipCover over any
                // floating blocked PiP window.
                return VisibleBlock(pkg, verdict, BlockRaise.NOTHING)
            }
            // #741 AB01: nothing on screen names this app, only the event does ([LateEventRead]).
            val eventOnly = !windowsReadAgain && pkg == active && snapshot.activePackage == null &&
                snapshot.windows.none { it.packageName == pkg }
            val step = policy.decide(pkg, snapshot.layout, blockedIsActive = pkg == active, nowMs = nowMs, elapsedMs = elapsedMs, eventOnly = eventOnly)
            val homeIsSafe = active == null || active == pkg || !isEssential(active)
            return VisibleBlock(pkg, verdict, if (homeIsSafe) step else step.copy(goHome = false))
        }
        policy.noBlockedWindow()
        return null
    }
}
