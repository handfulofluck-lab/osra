package com.familyshield.agent.security

/**
 * #828 / osra-security#43 / osra-security#33: while a lock or pause is on, the notification shade
 * must not stay open over the lock screen.
 *
 * Collapses by default inside `com.android.systemui`: on Android 14 / One UI, top-edge shade pulls
 * report `android.widget.FrameLayout` or `null`, so a positive allowlist of shade class names fails
 * open. `GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE` only closes an expanded shade, while named
 * non-shade systemui windows (volume panel, power menu, biometric prompt, keyguard bouncer) stay
 * excluded while focused and clear as soon as focus leaves `com.android.systemui`.
 */
object ShadePolicy {
    const val SHADE_PACKAGE = "com.android.systemui"

    private val NON_SHADE_CLASSES = listOf(
        "volumedialog",
        "globalactions",
        "actionsdialog",
        "biometric",
        "keyguard",
    )

    /** `GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE` exists from API 31. */
    const val MIN_API = 31

    fun shouldCollapse(
        locked: Boolean,
        packageName: String?,
        className: String?,
        apiLevel: Int,
        callRinging: Boolean = false,
    ): Boolean {
        if (!locked) return false
        if (apiLevel < MIN_API) return false
        if (callRinging) return false
        if (packageName != SHADE_PACKAGE) return false
        val name = className?.lowercase() ?: return true
        return NON_SHADE_CLASSES.none { name.contains(it) }
    }

    fun shouldCollapseOnContentChange(
        locked: Boolean,
        packageName: String?,
        lastKnownClass: String?,
        apiLevel: Int,
        callRinging: Boolean,
    ): Boolean = shouldCollapse(locked, packageName, lastKnownClass, apiLevel, callRinging)

    /**
     * Tracks the active `systemui` window class for content-change events, clearing any stale dialog
     * exclusion (`VolumeDialog`, `Keyguard`, etc.) when focus moves to another package or an unnamed
     * `systemui` window opens.
     */
    fun nextSystemUiClass(current: String?, eventPkg: String, eventClass: String?): String? =
        if (eventPkg == SHADE_PACKAGE) eventClass else null

    fun shouldRecheck(locked: Boolean, callRinging: Boolean): Boolean = locked && !callRinging

    /** #741 AL01: state-checked dismissals after the FINAL pulse, per shade episode (about 8 s more). */
    const val MAX_SHADE_FOLLOWUPS = 8

    /**
     * After the fixed pulses, dismiss again only while the shade still holds focus, Lock is on, no call
     * is ringing, and the episode's budget is not spent. The budget keeps it bounded, never a loop.
     */
    fun shouldFollowUp(locked: Boolean, callRinging: Boolean, shadeFocused: Boolean, followUpsDone: Int): Boolean =
        shouldRecheck(locked, callRinging) && shadeFocused && followUpsDone < MAX_SHADE_FOLLOWUPS

    /**
     * #741 AL01 E06 (hosted emulator): on #1871 at 5f901196, 16 dismissals over 7 s left a SystemUI window focused
     * over a showing LockActivity. On #1873 at 4bde32bf the trace showed why: every
     * `GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE` returned false (SystemUI registers that action only while it counts
     * the panel as expanded), while its NotificationShade window kept input focus, and bringing LockActivity to the
     * front changed nothing because Lock was already the focused app. So when the dismissal is refused and SystemUI
     * still holds focus, from the second follow-up on, send BACK, which goes to that focused SystemUI window and
     * closes the shade through its own back handling. At most [MAX_SHADE_BACKS] per episode.
     *
     * Never while the keyguard is locked (#87 / osra-security#95), and, like every Lock raise in the service
     * (#1852/#1854, `shouldRaiseOnUserPresent`), never while SOS, a call ([callBlocksShadeBack]), the PIN gate or
     * the Ring alarm is showing: a BACK must not reach any of those screens if one opened over the shade.
     */
    const val SHADE_BACK_FROM_FOLLOWUP = 2
    const val MAX_SHADE_BACKS = 2

    /**
     * osra-security#160: a call blocks the BACK when the platform reports one (any audio mode but normal) or the
     * ringing check sees one, and also when the audio mode cannot be read: an unknown call state never counts as idle.
     */
    fun callBlocksShadeBack(audioModeNormal: Boolean?, ringing: Boolean): Boolean = audioModeNormal != true || ringing

    fun shouldSendShadeBack(
        followUpsDone: Int,
        dismissed: Boolean,
        systemUiFocused: Boolean,
        lockShowing: Boolean,
        keyguardLocked: Boolean,
        backsDone: Int,
        sosShowing: Boolean,
        inCall: Boolean,
        pinGateShowing: Boolean,
        alarmRinging: Boolean,
    ): Boolean =
        followUpsDone >= SHADE_BACK_FROM_FOLLOWUP && !dismissed && systemUiFocused && lockShowing && !keyguardLocked &&
            backsDone < MAX_SHADE_BACKS &&
            !sosShowing && !inCall && !pinGateShowing && !alarmRinging
}
