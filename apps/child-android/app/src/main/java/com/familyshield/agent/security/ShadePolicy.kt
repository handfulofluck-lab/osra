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
     * #741 AL01 E06 (hosted emulator, #1871 at 5f901196): 16 dismissals over 7 s, and a SystemUI window still held
     * focus after every one while LockActivity stayed showing. Dismissing does not give the focus back, so from the
     * second follow-up on, bring LockActivity to the front, at most [MAX_LOCK_REFOCUS] times per episode. Never while
     * the keyguard is locked (LockActivity defers to it, #87 / osra-security#95) or when Lock is not on screen.
     * Like every other Lock raise in the service (#1852/#1854, `shouldRaiseOnUserPresent`), never while SOS, a call
     * (ringing, placed/answered, or call state unknown: [callBlocksRefocus]), the PIN gate or the Ring alarm is showing: `LockActivity.isShowing` counts
     * "started", not "in front", so `REORDER_TO_FRONT` must not depend on timing to stay behind those screens.
     */
    /**
     * osra-security#160: a call blocks the refocus when the platform reports one (any audio mode but normal) or the
     * ringing check sees one, and also when the audio mode cannot be read: an unknown call state never counts as idle.
     */
    fun callBlocksRefocus(audioModeNormal: Boolean?, ringing: Boolean): Boolean = audioModeNormal != true || ringing

    const val LOCK_REFOCUS_FROM_FOLLOWUP = 2
    const val MAX_LOCK_REFOCUS = 2

    fun shouldRefocusLock(
        followUpsDone: Int,
        systemUiFocused: Boolean,
        lockShowing: Boolean,
        keyguardLocked: Boolean,
        refocusesDone: Int,
        sosShowing: Boolean,
        inCall: Boolean,
        pinGateShowing: Boolean,
        alarmRinging: Boolean,
    ): Boolean =
        followUpsDone >= LOCK_REFOCUS_FROM_FOLLOWUP && systemUiFocused && lockShowing && !keyguardLocked &&
            refocusesDone < MAX_LOCK_REFOCUS &&
            !sosShowing && !inCall && !pinGateShowing && !alarmRinging
}
