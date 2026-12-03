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

    /** Own activity simple names that are enforcement/guard overlays and must NOT count as screen-on usage. */
    private val NON_COUNTING_OWN_ACTIVITIES: Set<String> = setOf(
        "BlockActivity",
        "LockActivity",
        "RingActivity",
        "TamperGuardActivity",
        "SosActivity",
    )

    /**
     * Returns `true` when our own package being in front should count toward today's screen-on
     * daily budget (e.g. Child Home in `PairingActivity` on an interactive, unlocked paired phone),
     * and `false` for enforcement overlays, unpaired setup, screen-off, or locked keyguard.
     */
    fun shouldCountOwnWindow(
        className: String?,
        paired: Boolean,
        screenInteractive: Boolean,
        keyguardLocked: Boolean,
    ): Boolean {
        if (!paired || !screenInteractive || keyguardLocked) return false
        val simple = className?.substringAfterLast('.')?.trim().orEmpty()
        if (simple.isEmpty()) return false
        return simple !in NON_COUNTING_OWN_ACTIVITIES
    }
}
