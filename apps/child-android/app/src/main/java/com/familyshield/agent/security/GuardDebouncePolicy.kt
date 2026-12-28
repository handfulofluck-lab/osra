package com.familyshield.agent.security

/**
 * #533 review: when the tamper guard may skip a protection screen because the PIN gate already covers it.
 *
 * The old rule was "1.5 s since the last launch", checked before anything was classified. Once the gate
 * stopped sending a Back first, the guarded screen stayed alive behind it: Recents → Settings inside 1.5 s
 * brought the screen back, its one state change fell inside the debounce, and a static screen sends no more.
 * The rule now: suppress only while the gate is **in front**, or **still being launched** (inside the window
 * and not yet resumed since that launch). A gate that has come up and gone away never suppresses.
 *
 * [GuardGateState] supplies the two flags; `onPause` of the gate lands before the next activity resumes, so
 * a screen that returns over a paused gate always sees `gateShowing = false`.
 *
 * osra-security#7: in split screen both halves are resumed, so a gate in one half stayed "showing" while a
 * protection screen was opened and reopened in the other. Two more inputs now beat the flags: a gate in
 * multi-window mode covers nothing, so it never suppresses; and a window-state change from a window other
 * than the one last guarded is a new screen, judged even while the gate is up.
 */
object GuardDebouncePolicy {

    /** How long a launched gate is given to come up before the guard would launch it again. */
    const val LAUNCH_WINDOW_MS: Long = 1_500L

    fun suppress(
        nowMs: Long,
        lastGuardMs: Long,
        gateShowing: Boolean,
        gateResumedSinceLaunch: Boolean,
        gateMultiWindow: Boolean = false,
        newWindow: Boolean = false,
    ): Boolean {
        if (gateMultiWindow || newWindow) return false
        if (gateShowing) return true
        val launchPending = nowMs - lastGuardMs < LAUNCH_WINDOW_MS && !gateResumedSinceLaunch
        return launchPending
    }
}

/**
 * Process-wide state of the PIN gate, written by [TamperGuardActivity] and read by the accessibility service
 * (same process). Volatile because they are written on the main thread and read on the service's event thread.
 */
object GuardGateState {
    /** True between the gate's `onResume` and `onPause`. */
    @Volatile var showing: Boolean = false

    /** Wall-clock time of the gate's last `onResume`, 0 before the first. */
    @Volatile var lastResumedMs: Long = 0L

    /** osra-security#7: true while the gate is resumed in split screen, pop-up or freeform. */
    @Volatile var multiWindow: Boolean = false

    /** Issue #1576: wall-clock time the guard's own gate last dismissed via `goHome()`, 0 before the first. */
    @Volatile var lastDismissedHomeMs: Long = 0L

    /** Whether the gate has come up since a launch at [launchMs]. */
    fun resumedSince(launchMs: Long): Boolean = lastResumedMs >= launchMs && lastResumedMs != 0L
}

/**
 * Issue #1576 (Ahmed, Redmi / MIUI 14, child 1601): after the guard's PIN gate dismisses via
 * [TamperGuardActivity.goHome], the guarded dialog underneath (e.g. MIUI's `com.miui.home`
 * uninstall confirmation) can still be tearing down for a fraction of a second (`Launcher EXITING`)
 * and emit a trailing window event for the **same** `(screen, package)`. Without a post-dismissal
 * settle window, the guard re-launches the PIN gate and increments [GuardAttemptWindow] to 2 for
 * one user action.
 *
 * Security boundaries preserved:
 * - Only active after an explicit `goHome()` dismissal of the guard gate (`dismissedHomeMs >= lastGuardMs`),
 *   so leaving the gate via Recents → Settings (#533) never enters the settle window.
 * - Only matches the **exact same** `(screen, package)` that was just guarded; opening any other
 *   protection screen or package inside the window is still guarded and counted immediately.
 * - Never suppresses while the gate is in multi-window mode (osra-security#7).
 * - Never suppresses an explicit fresh user tap (`explicitUserTrigger = true`, e.g. a new
 *   long-press → Uninstall tap via [LauncherUninstallTracker]), so a genuine fast retry still counts.
 * - Expires cleanly at [SETTLE_WINDOW_MS] (2 s), fails closed on backward clock jumps, and clears
 *   early when another non-OSRA package takes foreground in between.
 */
object GuardDismissSettlePolicy {

    /** Short teardown window after `goHome()` during which a trailing event for the same dialog is ignored. */
    const val SETTLE_WINDOW_MS: Long = 2_000L

    fun shouldIgnoreTeardown(
        nowMs: Long,
        lastGuardMs: Long,
        dismissedHomeMs: Long,
        guardedScreen: TamperScreen,
        guardedPackage: String?,
        currentScreen: TamperScreen,
        currentPackage: String?,
        gateMultiWindow: Boolean = false,
        explicitUserTrigger: Boolean = false,
    ): Boolean {
        if (gateMultiWindow || explicitUserTrigger) return false
        if (guardedScreen == TamperScreen.NONE || currentScreen == TamperScreen.NONE) return false
        if (guardedPackage.isNullOrBlank() || currentPackage.isNullOrBlank()) return false
        if (guardedScreen != currentScreen || guardedPackage != currentPackage) return false
        if (lastGuardMs <= 0L || dismissedHomeMs < lastGuardMs) return false
        val elapsedSinceDismiss = nowMs - dismissedHomeMs
        return elapsedSinceDismiss in 0L until SETTLE_WINDOW_MS
    }

    /**
     * Whether a foreground window change to [foregroundPackage] means the guarded screen has left
     * the screen, so any pending settle window for [guardedPackage] should be cleared early.
     * Ignores OSRA's own package (the gate itself finishing) and null/blank packages.
     */
    fun shouldClearOnWindowChange(
        foregroundPackage: String?,
        guardedPackage: String?,
        ownPackage: String,
    ): Boolean {
        if (foregroundPackage.isNullOrBlank() || guardedPackage.isNullOrBlank()) return false
        if (foregroundPackage == ownPackage) return false
        return foregroundPackage != guardedPackage
    }
}

/**
 * osra-security#7: what a gate that finds itself sharing the screen does. Only the guard's gate refuses, by going
 * Home: it is already the root of a non-resizeable task, so a relaunch would land on the same instance. An in-app
 * gate stays, because its caller needs the result and the action it protects runs only after the PIN.
 */
object GuardMultiWindowPolicy {
    fun goHome(guardGate: Boolean, inMultiWindow: Boolean): Boolean = guardGate && inMultiWindow
}
