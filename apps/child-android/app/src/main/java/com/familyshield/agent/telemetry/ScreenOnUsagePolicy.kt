package com.familyshield.agent.telemetry

/**
 * #1442 (Ahmed & Karim decision, 2 Dec): screen-time daily limit must count whenever the screen is
 * ON and unlocked — including OSRA Home, launcher, and Settings — while enforcement overlays
 * (block screen, lock screen, ring alarm, PIN tamper guard, SOS) still close the blocked app's
 * interval without charging it (#284).
 */
object ScreenOnUsagePolicy {

    /** Child Home activity class name used by direct resume & accessibility screen-on guards (#1442). */
    const val CHILD_HOME_CLASS: String = "com.familyshield.agent.setup.PairingActivity"

    private const val CHILD_HOME_SIMPLE_NAME: String = "PairingActivity"

    /**
     * #1442 (Ahmed 7369995060, Claude 7370842824): screen-time daily limit counts ONLY when the
     * screen is ON (`screenInteractive`) AND UNLOCKED (`!keyguardLocked`). Lock-screen or screen-off
     * events (e.g. `com.android.systemui` wakes) must close any open interval and never start one.
     */
    fun shouldCountScreenTime(
        screenInteractive: Boolean,
        keyguardLocked: Boolean,
    ): Boolean = screenInteractive && !keyguardLocked

    /**
     * Returns `true` when our own package being in front should count toward today's screen-on
     * daily budget (specifically Child Home in `PairingActivity` on an interactive, unlocked paired
     * phone), and `false` for enforcement overlays, dialogs opened from them, unpaired setup,
     * screen-off, or locked keyguard.
     */
    fun shouldCountOwnWindow(
        className: String?,
        paired: Boolean,
        screenInteractive: Boolean,
        keyguardLocked: Boolean,
    ): Boolean {
        if (!paired || !shouldCountScreenTime(screenInteractive, keyguardLocked)) return false
        val simple = className?.substringAfterLast('.')?.trim().orEmpty()
        return simple == CHILD_HOME_SIMPLE_NAME
    }

    /**
     * #1442, Ahmed's rule (7410550983, Karim agreed): while the screen is on and unlocked, OSRA's own screens
     * count toward the device's daily screen time (Child Home, setup, settings), EXCEPT the enforcement
     * screens, which stay free (Karim 3 Dec; #1554): when [freeScreenVisible] is true (block, ask-parent,
     * lock, location-off, ring, PIN guard, SOS resumed, see [EnforcementScreenTracker]) nothing counts. The time goes to [com.familyshield.agent.enforcement.EssentialPackages.SCREEN_ON_HOME_BUCKET],
     * never to the app behind an overlay, so #284 holds: a blocked app's own allowance is not charged.
     * The window class no longer matters: on build 1499 an unknown or stale class (dialogs, a service bound
     * after Home opened) and every System UI tick over OSRA closed the interval, so Child Home froze.
     */
    fun shouldCountOwnScreen(
        paired: Boolean,
        screenInteractive: Boolean,
        keyguardLocked: Boolean,
        freeScreenVisible: Boolean = false,
    ): Boolean = paired && !freeScreenVisible && shouldCountScreenTime(screenInteractive, keyguardLocked)
}
