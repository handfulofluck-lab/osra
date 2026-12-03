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
}
