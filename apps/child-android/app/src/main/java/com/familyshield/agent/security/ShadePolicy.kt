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

    /** #741 AL01 / osra-security#161: slower ongoing watch after the single Home fallback. */
    const val SHADE_FOLLOWUP_INTERVAL_MS = 1_000L
    const val SHADE_SLOW_FOLLOWUP_MS = 2_500L

    /** #741 AL01 / osra-security#161: bounded post-Home Lock raise + recheck schedule. */
    const val SHADE_POST_HOME_RAISE_DELAY_MS = 120L
    const val SHADE_POST_HOME_RECHECK_1_MS = 350L
    const val SHADE_POST_HOME_RECHECK_2_MS = 600L

    /**
     * After the fixed pulses, dismiss again only while the shade still holds focus, Lock is on, no call
     * is ringing, and either the initial 8-step budget is not spent or a single Home fallback has already
     * run in this episode (one Home per episode, then keep looking more slowly until Lock has focus).
     */
    fun shouldFollowUp(
        locked: Boolean,
        callRinging: Boolean,
        shadeFocused: Boolean,
        followUpsDone: Int,
        homeFallbacksDone: Int = 0,
    ): Boolean =
        shouldRecheck(locked, callRinging) && shadeFocused &&
            (followUpsDone < MAX_SHADE_FOLLOWUPS || homeFallbacksDone >= MAX_SHADE_HOME_FALLBACKS)

    fun followUpDelayMs(followUpsDone: Int): Long =
        if (followUpsDone < MAX_SHADE_FOLLOWUPS) SHADE_FOLLOWUP_INTERVAL_MS else SHADE_SLOW_FOLLOWUP_MS

    /**
     * #741 AL01 / osra-security#161: immediately after Home fallback fires, raise LockActivity
     * only while Lock is still active and every protected-screen veto is clear.
     */
    fun shouldRaiseLockAfterShadeHome(
        locked: Boolean,
        keyguardLocked: Boolean,
        sosShowing: Boolean,
        inCall: Boolean,
        pinGateShowing: Boolean,
        alarmRinging: Boolean,
    ): Boolean =
        locked && !keyguardLocked && !sosShowing && !inCall && !pinGateShowing && !alarmRinging

    /**
     * #741 AL01 / osra-security#161: after raising Lock right after Home, check again shortly
     * afterwards and raise once more if a late-landing Home buried LockActivity.
     */
    fun shouldRecheckRaiseLockAfterShadeHome(
        lockHasFocus: Boolean,
        shadeFocused: Boolean,
        locked: Boolean,
        keyguardLocked: Boolean,
        sosShowing: Boolean,
        inCall: Boolean,
        pinGateShowing: Boolean,
        alarmRinging: Boolean,
    ): Boolean =
        (!lockHasFocus || shadeFocused) &&
            shouldRaiseLockAfterShadeHome(locked, keyguardLocked, sosShowing, inCall, pinGateShowing, alarmRinging)

    /**
     * #741 AL01 / osra-security#161: reset the shade-episode counters (including the single-Home
     * budget) only when Lock genuinely holds focus AND a fresh window check confirmed no shade
     * panel is present (`panelWindowPresent == false`). A momentary focus return while the panel
     * is still open (`true`) or unreadable (`null`) fails closed and keeps the episode open.
     */
    fun shouldResetShadeEpisode(lockHasFocus: Boolean, panelWindowPresent: Boolean?): Boolean =
        lockHasFocus && panelWindowPresent == false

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
        homeFallbacksDone: Int = 0,
        hasPanelMarker: Boolean = false,
    ): Boolean =
        followUpsDone >= SHADE_RESYNC_FROM_FOLLOWUP && !dismissed && focusedShadeWindow && hasPanelMarker &&
            lockShowing && !keyguardLocked && resyncsDone < MAX_SHADE_RESYNCS && homeFallbacksDone == 0 &&
            !sosShowing && !inCall && !pinGateShowing && !alarmRinging

    /** #741 / osra-security#161: API 34 only until device evidence covers another Android version. */
    const val SHADE_HOME_FALLBACK_API = 34

    /** #741 / osra-security#161: at most one Home fallback attempt per shade episode. */
    const val MAX_SHADE_HOME_FALLBACKS = 1

    /**
     * #741 / osra-security#161: strictly gated fallback when SystemUI's notification shade stays
     * focused over Lock and platform dismissal is refused because action 15 is not registered.
     *
     * Every condition is mandatory and fails closed on unreadable (`null`) inputs:
     * - [buildSwitchEnabled]: build-time constant (always `false` in release builds).
     * - [apiLevel]: strictly [SHADE_HOME_FALLBACK_API] (API 34).
     * - [dismissRefused]: the preceding `GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE` returned `false`.
     * - [panelCollapsed]: `true` when node-scoped `ACTION_COLLAPSE` already succeeded (skips Home).
     * - [homeFallbacksDone]: strictly `< MAX_SHADE_HOME_FALLBACKS` (at most 1 per shade episode).
     * - [focusedShadeWindow]: fresh read confirmed focused SystemUI `TYPE_SYSTEM` window (`true` only).
     * - [hasPanelMarker]: fresh read in that same window found a reviewed [PANEL_MARKER_IDS] node (`true` only).
     * - [hasDismissAction15]: fresh `getSystemActions()` read confirmed action 15 is absent (`false` only;
     *   `true` or unreadable `null` refuses).
     * - All existing vetoes read fresh immediately before the call:
     *   [locked], [lockShowing], ![keyguardLocked], ![sosShowing], ![inCall], ![pinGateShowing], ![alarmRinging].
     */
    fun shouldFallbackHomeForShade(
        buildSwitchEnabled: Boolean,
        apiLevel: Int,
        dismissRefused: Boolean,
        panelCollapsed: Boolean,
        homeFallbacksDone: Int,
        focusedShadeWindow: Boolean?,
        hasPanelMarker: Boolean?,
        hasDismissAction15: Boolean?,
        locked: Boolean,
        lockShowing: Boolean,
        keyguardLocked: Boolean,
        sosShowing: Boolean,
        inCall: Boolean,
        pinGateShowing: Boolean,
        alarmRinging: Boolean,
    ): Boolean =
        buildSwitchEnabled &&
            apiLevel == SHADE_HOME_FALLBACK_API &&
            dismissRefused &&
            !panelCollapsed &&
            homeFallbacksDone < MAX_SHADE_HOME_FALLBACKS &&
            focusedShadeWindow == true &&
            hasPanelMarker == true &&
            hasDismissAction15 == false &&
            locked &&
            lockShowing &&
            !keyguardLocked &&
            !sosShowing &&
            !inCall &&
            !pinGateShowing &&
            !alarmRinging

    /**
     * #741 / osra-security#161: executes the fresh-read gate and dispatches [performHome] only when
     * every positive check and veto passes at call time. Returns `null` when skipped (without invoking
     * [performHome]), or the boolean result of [performHome] when dispatched.
     *
     * Kept pure/injectable so JVM tests exercise the exact call-time dispatch path — including a veto
     * (e.g., SOS, PIN gate, Ring, call, keyguard) activating between the refused dismissal and the press.
     */
    fun executeShadeHomeFallback(
        buildSwitchEnabled: Boolean,
        apiLevel: Int,
        dismissRefused: Boolean,
        panelCollapsed: Boolean,
        homeFallbacksDone: Int,
        readFocusedShadeAndMarker: () -> Pair<Boolean?, Boolean?>,
        readHasDismissAction15: () -> Boolean?,
        readLocked: () -> Boolean,
        readLockShowing: () -> Boolean,
        readKeyguardLocked: () -> Boolean,
        readSosShowing: () -> Boolean,
        readInCall: () -> Boolean,
        readPinGateShowing: () -> Boolean,
        readAlarmRinging: () -> Boolean,
        onBeforePerformHome: () -> Unit = {},
        performHome: () -> Boolean,
    ): Boolean? {
        if (!buildSwitchEnabled || apiLevel != SHADE_HOME_FALLBACK_API) return null
        if (!dismissRefused || panelCollapsed || homeFallbacksDone >= MAX_SHADE_HOME_FALLBACKS) return null
        val (focusedShadeWindow, hasPanelMarker) = readFocusedShadeAndMarker()
        val hasDismissAction15 = readHasDismissAction15()
        val allowed = shouldFallbackHomeForShade(
            buildSwitchEnabled = buildSwitchEnabled,
            apiLevel = apiLevel,
            dismissRefused = dismissRefused,
            panelCollapsed = panelCollapsed,
            homeFallbacksDone = homeFallbacksDone,
            focusedShadeWindow = focusedShadeWindow,
            hasPanelMarker = hasPanelMarker,
            hasDismissAction15 = hasDismissAction15,
            locked = readLocked(),
            lockShowing = readLockShowing(),
            keyguardLocked = readKeyguardLocked(),
            sosShowing = readSosShowing(),
            inCall = readInCall(),
            pinGateShowing = readPinGateShowing(),
            alarmRinging = readAlarmRinging(),
        )
        if (!allowed) return null
        onBeforePerformHome()
        return performHome()
    }

    /**
     * The wait for a dialer is over and Lock is about to come up, with the notification panel still open. Home closes the
     * panel, so Lock opens in front of nothing. Same switch and Android version as [executeShadeHomeFallback], and every
     * veto is read right before the press. Returns `null` when nothing was pressed: Lock then opens as before.
     */
    fun executeHomeBeforeLock(
        buildSwitchEnabled: Boolean,
        apiLevel: Int,
        readFocusedShadeAndMarker: () -> Pair<Boolean?, Boolean?>,
        readMayRaiseLock: () -> Boolean,
        performHome: () -> Boolean,
    ): Boolean? {
        if (!buildSwitchEnabled || apiLevel != SHADE_HOME_FALLBACK_API) return null
        val (focusedShadeWindow, hasPanelMarker) = readFocusedShadeAndMarker()
        if (focusedShadeWindow != true || hasPanelMarker != true || !readMayRaiseLock()) return null
        return performHome()
    }
}
