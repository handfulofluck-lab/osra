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
     * #741 AL01 E06 (hosted emulator, #1873 at b92123ce): after the immediate dismissals raced SystemUI's own expand
     * animation, every later `GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE` returned false (SystemUI registers that action
     * only while it counts the panel as expanded), yet `dumpsys window visible` still listed NotificationShade above
     * LockActivity and it kept focus for the test's whole 8 s. SystemUI's two views of the panel disagree, so no
     * dismissal can close it. Re-sync: from the second follow-up on, when the dismissal was refused and the focused
     * window is SystemUI's system window, ask SystemUI to expand the panel (`GLOBAL_ACTION_NOTIFICATIONS`, which
     * acts on the notification panel only), then dismiss it [SHADE_RESYNC_DISMISS_MS] later, when the dismiss action
     * is registered again. At most [MAX_SHADE_RESYNCS] per episode.
     *
     * Never over a locked keyguard (#87 / osra-security#95), and, like every Lock raise in the service
     * (#1852/#1854), never while SOS, a call ([callBlocksShadeResync]), the PIN gate or the Ring alarm is showing.
     * The focused-window check is a fresh read taken just before the action; an unreadable window is no match. It
     * identifies SystemUI's focused system-type window (package and type), not the panel view itself; the panel is
     * what the two platform actions act on.
     */
    const val SHADE_RESYNC_FROM_FOLLOWUP = 2
    const val MAX_SHADE_RESYNCS = 2
    const val SHADE_RESYNC_DISMISS_MS = 250L

    /**
     * #741 AL01 E06 (main 7fedb137, after #1873): SystemUI accepted the re-sync expand, yet the dismissal 250 ms later
     * and every later one were still refused, so the dismiss action never registers in that state. osra-security#161
     * refuses a global BACK (Android picks its recipient at dispatch). The last step is node-scoped instead: after a
     * refused post-re-sync dismissal, with every veto still clear and Lock showing, perform ACTION_COLLAPSE on the
     * marked panel inside SystemUI's focused window ([isPanelCollapseTarget]), found in one fresh read.
     */
    fun shouldCollapseShadeNode(dismissRefused: Boolean, vetoesClear: Boolean, lockShowing: Boolean): Boolean =
        dismissRefused && vetoesClear && lockShowing

    const val MAX_COLLAPSE_SCAN_NODES = 40
    const val MIN_COLLAPSE_AREA_PCT = 50

    /**
     * osra-security#161: the reviewed, stable identity of SystemUI's notification panel (AOSP `NotificationPanelView`,
     * `status_bar_expanded.xml`). A build that names its panel differently has no marker here, and the collapse is
     * skipped.
     */
    val PANEL_MARKER_IDS: Set<String> = setOf("com.android.systemui:id/notification_panel")

    fun isPanelMarker(viewIdResourceName: String?): Boolean = viewIdResourceName != null && viewIdResourceName in PANEL_MARKER_IDS

    /**
     * The collapse target is the marked panel ([isPanelMarker]) inside SystemUI, offering ACTION_COLLAPSE, covering at
     * least [MIN_COLLAPSE_AREA_PCT] of the window. Package, action and size alone never qualify a node.
     */
    fun isPanelCollapseTarget(isMarkedPanel: Boolean, offersCollapse: Boolean, areaPctOfWindow: Int, packageName: String?): Boolean =
        isMarkedPanel && offersCollapse && areaPctOfWindow >= MIN_COLLAPSE_AREA_PCT && packageName == SHADE_PACKAGE

    /** osra-security#161: a system package on Xiaomi phones. Recognised for the log only, never acted on. */
    const val XIAOMI_PANEL_PACKAGE = "miui.systemui.plugin"

    /** One of four fixed words; another app's name never reaches the log. */
    fun panelOwner(focusedPackage: String?): String = when (focusedPackage) {
        null -> "unreadable"
        SHADE_PACKAGE -> "systemui"
        XIAOMI_PANEL_PACKAGE -> "xiaomi"
        else -> "other"
    }

    /** Most action ids kept in the E06 trace. */
    const val MAX_TRACE_ACTION_IDS = 12

    /**
     * #741 E06 diagnostics: the platform action ids a node offers, sorted, at most [MAX_TRACE_ACTION_IDS], joined by
     * "+". Integers only (no labels, which can carry app text); "none" for an empty list and "unreadable" for null.
     */
    fun actionIdsForTrace(ids: List<Int>?): String = when {
        ids == null -> "unreadable"
        ids.isEmpty() -> "none"
        else -> ids.distinct().sorted().take(MAX_TRACE_ACTION_IDS).joinToString("+")
    }

    /** osra-security#163: a missing service or failed read (null) counts as a locked keyguard. */
    fun keyguardLockedOrUnknown(read: Boolean?): Boolean = read != false

    /**
     * osra-security#163: the delayed dismissal after a re-sync runs only if SystemUI accepted the expand request and,
     * on fresh state at run time, Lock is still on and no veto (keyguard, SOS, call, PIN gate, Ring) is active.
     */
    fun shouldDismissAfterResync(
        expandAccepted: Boolean,
        locked: Boolean,
        keyguardLocked: Boolean,
        sosShowing: Boolean,
        inCall: Boolean,
        pinGateShowing: Boolean,
        alarmRinging: Boolean,
    ): Boolean =
        expandAccepted && locked && !keyguardLocked && !sosShowing && !inCall && !pinGateShowing && !alarmRinging

    /** osra-security#160: any audio mode but normal, ringing, or an unreadable mode (null) counts as a call. */
    fun callBlocksShadeResync(audioModeNormal: Boolean?, ringing: Boolean): Boolean = audioModeNormal != true || ringing

    /** The focused window is SystemUI's (system type, root package [SHADE_PACKAGE]); null facts never match. */
    fun isFocusedShadeWindow(focusedIsSystemType: Boolean?, focusedRootPackage: String?): Boolean =
        focusedIsSystemType == true && focusedRootPackage == SHADE_PACKAGE

    fun shouldResyncShade(
        followUpsDone: Int,
        dismissed: Boolean,
        focusedShadeWindow: Boolean,
        lockShowing: Boolean,
        keyguardLocked: Boolean,
        resyncsDone: Int,
        sosShowing: Boolean,
        inCall: Boolean,
        pinGateShowing: Boolean,
        alarmRinging: Boolean,
    ): Boolean =
        followUpsDone >= SHADE_RESYNC_FROM_FOLLOWUP && !dismissed && focusedShadeWindow && lockShowing &&
            !keyguardLocked && resyncsDone < MAX_SHADE_RESYNCS &&
            !sosShowing && !inCall && !pinGateShowing && !alarmRinging
}
