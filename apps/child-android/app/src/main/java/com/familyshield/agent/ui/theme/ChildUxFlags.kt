package com.familyshield.agent.ui.theme

/**
 * Runtime feature switches for the #1179 UX final screens, each defaulting to the new screen
 * while preserving the previous screen as an instant fallback.
 */
object ChildUxFlags {
    /** C-01 Child home screen; when false, [com.familyshield.agent.setup.PairingActivity] renders the legacy status screen. */
    @Volatile
    var c01ChildHomeEnabled: Boolean = true

    /** C-05 First run (permissions before pairing #1174 + transparency card + agreement last); false restores legacy order. */
    @Volatile
    var c05FirstRunEnabled: Boolean = true

    /**
     * Issue #1236 (after-test contingency): default-off switch for Xiaomi/MIUI fallback when MIUI
     * still aborts Lock/Block/Guard Activity starts (`TYPE_ACCESSIBILITY_OVERLAY` backstop + daily
     * parent alert) and separate `capabilities.grants.miui_popup` (`confirmed_unverified`) reporting.
     */
    @Volatile
    var miuiLockBackstopEnabled: Boolean = false

    /**
     * osra-security#161: default-off switch for the strip over the status bar while Lock is in front, Xiaomi phones
     * only ([com.familyshield.agent.security.StatusBarStripPolicy]). Turning it on needs Ahmed's ruling after rows
     * on a real Xiaomi.
     */
    @Volatile
    var xiaomiStatusBarStripEnabled: Boolean = false

    /** C-02 Time's up / blocked screen; when false, [com.familyshield.agent.enforcement.BlockActivity] renders the legacy fallback. */
    @Volatile
    var c02BlockedScreenEnabled: Boolean = true
}
