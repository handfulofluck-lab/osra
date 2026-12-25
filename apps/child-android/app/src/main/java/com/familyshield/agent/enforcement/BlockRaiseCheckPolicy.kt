package com.familyshield.agent.enforcement

/**
 * What the service reads, at the moment of the check, before it raises a lost block screen again
 * (#741 AB01/AB05). Every field is a fresh read; nothing is carried over from the first raise.
 */
data class BlockRaiseCheck(
    /** Monotonic time of the raise being checked, and of this check. */
    val raisedAtMs: Long,
    val nowMs: Long,
    /** Normal layout with a home app as the active window. */
    val launcherInFront: Boolean,
    /** Any window of ours is on screen: the block screen itself, or a screen it must not cover. */
    val ownWindowShowing: Boolean,
    val stillBlocked: Boolean,
    val consentPaused: Boolean,
    val paired: Boolean,
    val setupComplete: Boolean,
    /** Monotonic time the child last left the block screen by its own exit or Back, 0 for never. */
    val childLeftAtMs: Long,
    val screenOn: Boolean,
    val keyguardLocked: Boolean,
    val sosShowing: Boolean,
    val inCall: Boolean,
    val locked: Boolean,
    val ringing: Boolean,
    val askParentShowing: Boolean,
    val parentPinShowing: Boolean,
    val filterRecoveryNeeded: Boolean,
    val permissionPromptShowing: Boolean,
)

/**
 * #741 AB01/AB05: our Home can land after the block screen was raised and bury it, with no blocked
 * window left to start another raise. The child then sees the home screen and no explanation.
 *
 * So each raise that followed our own Home, in the normal layout, is checked **once**. If the launcher is
 * in front and none of our screens is, the block screen is raised one more time, without Home. The
 * extra raise is never checked itself, so this cannot loop. Ruling: Ahmed, 23 Dec 2026.
 */
object BlockRaiseCheckPolicy {
    /** Late enough for a buried screen to be gone, with room before [CHECK_WINDOW_MS]. */
    const val CHECK_DELAY_MS: Long = 1_200L

    /** The extra raise belongs to the raise it follows; a check that runs later than this does nothing. */
    const val CHECK_WINDOW_MS: Long = 2_500L

    fun shouldRaiseAgain(c: BlockRaiseCheck): Boolean {
        val inTime = c.nowMs - c.raisedAtMs in 0..CHECK_WINDOW_MS
        val lost = c.launcherInFront && !c.ownWindowShowing
        val mayBlock = c.stillBlocked && !c.consentPaused && c.paired && c.setupComplete
        val childLeft = c.childLeftAtMs != 0L && c.childLeftAtMs >= c.raisedAtMs
        val mustNotCover = !c.screenOn || c.keyguardLocked || c.sosShowing || c.inCall || c.locked || c.ringing ||
            c.askParentShowing || c.parentPinShowing || c.filterRecoveryNeeded || c.permissionPromptShowing
        return inTime && lost && mayBlock && !childLeft && !mustNotCover
    }

    /** Android's permission prompt; before Android 10 it belonged to the package installer. */
    fun isPermissionPrompt(pkg: String?): Boolean =
        pkg != null && (pkg.endsWith(".permissioncontroller") || pkg.endsWith(".packageinstaller"))
}

/** When the child last left the block screen by its own exit or Back; written by [BlockActivity]. */
object BlockScreenExit {
    @Volatile var leftAtMs: Long = 0L

    /** The block screen is resumed: nothing has come over it. */
    @Volatile var inFront: Boolean = false
}

/**
 * One attempt per raise, however many times its screen is started.
 *
 * The extra raise carries the id of the raise it repeats. Simply not counting it would be wrong as well:
 * the first screen can be removed before its `onCreate`, and the attempt would then never be counted.
 */
class BlockAttemptOnce {
    private var lastCounted: String? = null

    /** True the first time [raiseId] is seen. A start with no id counts, as before. */
    @Synchronized
    fun firstTime(raiseId: String?): Boolean {
        if (raiseId == null) return true
        if (raiseId == lastCounted) return false
        lastCounted = raiseId
        return true
    }
}
