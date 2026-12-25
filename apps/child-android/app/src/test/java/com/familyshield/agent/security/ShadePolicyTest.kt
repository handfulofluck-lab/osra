package com.familyshield.agent.security

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * #828 / osra-security#43 / osra-security#33: while a lock or pause is active, the notification shade
 * must collapse so notification content and inline replies cannot be used over the lock screen.
 *
 * Mutants stated beside each check per AGENTS.md §3:
 * - M1: return false from [ShadePolicy.shouldCollapse] when `className == "android.widget.FrameLayout"`
 *   or `null` -> Android 14 / One UI shade swipe stays open.
 * - M2: omit `!callRinging` in [ShadePolicy.shouldCollapse] or [ShadePolicy.shouldRecheck] -> an
 *   incoming cellular call's heads-up Answer is collapsed while locked with screen on.
 * - M3: keep `current` in [ShadePolicy.nextSystemUiClass] when `eventPkg != SHADE_PACKAGE` or when
 *   `eventClass == null` -> closing VolumeDialog or unlocking Keyguard into LockActivity leaves a
 *   dialog class cached and suppresses [ShadePolicy.shouldCollapseOnContentChange].
 * - M4: drop `LockState.isActive(this)` from `CallEnforcer`'s or `MediaEnforcer`'s `isBlocked` wiring ->
 *   non-essential calls/media are allowed during lock/pause (osra-security#33).
 * - M5: drop `if (!TamperScreenPolicy.mayHostProtectionScreen(pkg)) return` -> synchronous binder stall
 *   during shade teardown can ANR the service.
 * - M6 (#741 AL01): drop the TAIL / FINAL pulses -> on a loaded device the shade that finishes settling
 *   after 700 ms stays over LockActivity (hosted emulator, 13 Dec, four runs).
 * - M7 (#741 AL01 follow-up): drop `shadeFocused` or the budget from [ShadePolicy.shouldFollowUp], or never
 *   call `scheduleShadeFollowUp()` from the FINAL pulse -> a shade that finishes expanding after 2 s keeps
 *   focus over LockActivity (hosted emulator, #1850 at 80c9e760, 14 Dec), or the dismissals never stop.
 * - M8 (#741 AL01 E06 at #1870's folded head 4ed4b22f): drop the LockFocusWatcher registration, its
 *   focus-loss callback or the `lockUnfocused` input -> when SystemUI sends no qualifying window event, or the window list does not mark
 *   the shade focused, nothing dismisses it and NotificationShade keeps focus for the test's whole 8 s.
 * - M9 (#741 AL01 E06; #1873 at b92123ce: every dismissal refused while NotificationShade stayed visible and focused):
 *   drop the panel re-sync, or [ShadePolicy.shouldResyncShade]'s `dismissed`, focused-SystemUI-window, keyguard or
 *   budget term -> the shade stays over Lock (E06 red), the panel is expanded although it closed, over another surface,
 *   over a locked keyguard (#87), or on every follow-up. Drop any SOS, call, PIN gate or Ring term -> the panel can
 *   be expanded over that screen (#1852/#1854). Return true from [ShadePolicy.isFocusedShadeWindow] for a null fact,
 *   or false from [ShadePolicy.callBlocksShadeResync] for an unreadable audio mode -> unknown counts as a match or as
 *   idle (osra-security#160/#161).
 */
class ShadePolicyTest {

    @Test
    fun `a locked child opening the shade is collapsed`() {
        assertTrue(ShadePolicy.shouldCollapse(true, "com.android.systemui", "com.android.systemui.shade.NotificationShadeWindowView", 34))
        assertTrue(ShadePolicy.shouldCollapse(true, "com.android.systemui", "com.android.systemui.statusbar.phone.StatusBarWindowView", 33))
    }

    @Test
    fun `an unnamed systemui window is still collapsed, a named other one is not`() {
        // Mutant M1: treat null className as non-shade -> fails here.
        assertTrue(ShadePolicy.shouldCollapse(true, "com.android.systemui", null, 34))
        assertFalse(ShadePolicy.shouldCollapse(true, "com.android.systemui", "com.android.systemui.volume.VolumeDialog", 34))
    }

    @Test
    fun `the measured Android 14 event collapses because systemui reports FrameLayout`() {
        // Mutant M1: positive-only allowlist of shade classes -> fails on FrameLayout.
        assertTrue(ShadePolicy.shouldCollapse(true, "com.android.systemui", "android.widget.FrameLayout", 34))
    }

    @Test
    fun `the measured non-shade dialogs are excluded by name`() {
        assertFalse(ShadePolicy.shouldCollapse(true, "com.android.systemui", "com.android.systemui.globalactions.GlobalActionsDialogLite\$ActionsDialogLite", 34))
        assertFalse(ShadePolicy.shouldCollapse(true, "com.android.systemui", "com.android.systemui.volume.VolumeDialogImpl\$CustomDialog", 34))
        assertFalse(ShadePolicy.shouldCollapse(true, "com.android.systemui", "com.android.systemui.biometrics.AuthContainerView", 34))
        assertFalse(ShadePolicy.shouldCollapse(true, "com.android.systemui", "com.android.keyguard.KeyguardHostView", 34))
    }

    @Test
    fun `without a lock the shade is left alone`() {
        assertFalse(ShadePolicy.shouldCollapse(false, "com.android.systemui", "com.android.systemui.shade.NotificationShadeWindowView", 34))
    }

    @Test
    fun `below API 31 there is no collapse action, so nothing is sent`() {
        assertFalse(ShadePolicy.shouldCollapse(true, "com.android.systemui", "com.android.systemui.shade.NotificationShadeWindowView", 30))
    }

    @Test
    fun `another package is never collapsed`() {
        assertFalse(ShadePolicy.shouldCollapse(true, "com.whatsapp", "com.whatsapp.Conversation", 34))
        assertFalse(ShadePolicy.shouldCollapse(true, "com.whatsapp", null, 34))
        assertFalse(ShadePolicy.shouldCollapse(true, "com.whatsapp", "android.widget.FrameLayout", 34))
    }

    @Test
    fun `a ringing incoming call is never collapsed, however it is drawn`() {
        // Mutant M2: ignore callRinging -> fails here.
        assertFalse(ShadePolicy.shouldCollapse(true, "com.android.systemui", "com.android.systemui.statusbar.phone.StatusBarWindowView", 34, callRinging = true))
        assertFalse(ShadePolicy.shouldCollapse(true, "com.android.systemui", "com.android.systemui.shade.NotificationShadeWindowView", 34, callRinging = true))
    }

    @Test
    fun `during a placed or answered call the shade is collapsed again`() {
        assertTrue(ShadePolicy.shouldCollapse(true, "com.android.systemui", "com.android.systemui.shade.NotificationShadeWindowView", 34, callRinging = false))
    }

    @Test
    fun `a content change under systemui re-collapses while locked, and the dialogs stay excluded`() {
        assertTrue(ShadePolicy.shouldCollapseOnContentChange(true, "com.android.systemui", null, 34, false))
        assertTrue(ShadePolicy.shouldCollapseOnContentChange(true, "com.android.systemui", "android.widget.FrameLayout", 34, false))
        assertFalse(ShadePolicy.shouldCollapseOnContentChange(true, "com.android.systemui", "com.android.systemui.volume.VolumeDialogImpl\$CustomDialog", 34, false))
        assertFalse(ShadePolicy.shouldCollapseOnContentChange(true, "com.whatsapp", null, 34, false))
        assertFalse(ShadePolicy.shouldCollapseOnContentChange(true, "com.android.systemui", null, 34, true))
    }

    @Test
    fun `leaving systemui or seeing a null systemui class clears stale dialog state`() {
        // Mutant M3: keep `current` when another window takes focus or when systemui emits null class ->
        // an earlier VolumeDialog or Keyguard class poisons subsequent content-change collapses.
        val afterDialog = ShadePolicy.nextSystemUiClass(
            current = null,
            eventPkg = "com.android.systemui",
            eventClass = "com.android.systemui.volume.VolumeDialogImpl\$CustomDialog",
        )
        assertEquals("com.android.systemui.volume.VolumeDialogImpl\$CustomDialog", afterDialog)

        val afterLockResumes = ShadePolicy.nextSystemUiClass(
            current = afterDialog,
            eventPkg = "com.osratech.child.full",
            eventClass = "com.familyshield.agent.commands.LockActivity",
        )
        assertNull(afterLockResumes)
        assertTrue(ShadePolicy.shouldCollapseOnContentChange(true, "com.android.systemui", afterLockResumes, 34, false))

        val afterUnnamedSystemUi = ShadePolicy.nextSystemUiClass(
            current = afterDialog,
            eventPkg = "com.android.systemui",
            eventClass = null,
        )
        assertNull(afterUnnamedSystemUi)
    }

    @Test
    fun `the re-check sends only while locked and not ringing`() {
        assertTrue(ShadePolicy.shouldRecheck(locked = true, callRinging = false))
        assertFalse(ShadePolicy.shouldRecheck(locked = false, callRinging = false))
        assertFalse(ShadePolicy.shouldRecheck(locked = true, callRinging = true))
    }

    @Test
    fun `the service guards the protection-screen read and schedules all three fixed-deadline pulses`() {
        val source = source("apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        // Mutant M5: delete this guard and systemui shade teardown calls rootInActiveWindow synchronously.
        assertTrue(source.contains("if (!TamperScreenPolicy.mayHostProtectionScreen(pkg)) return"))
        assertTrue(source.contains("scheduleShadeRecheck(delayMs = SHADE_RECHECK_MS, slot = ShadePulse.STATE)"))
        assertTrue(source.contains("scheduleShadeRecheck(delayMs = SHADE_LATE_RECHECK_MS, slot = ShadePulse.LATE)"))
        assertTrue(source.contains("scheduleShadeRecheck(delayMs = SHADE_CONTENT_RECHECK_MS, slot = ShadePulse.CONTENT)"))
        assertTrue(source.contains("if (shadePulse(slot) != null) return"))
        assertTrue(source.contains("shadeRecheck?.let { ringRecheckHandler.removeCallbacks(it) }"))
        assertTrue(source.contains("shadeLateRecheck?.let { ringRecheckHandler.removeCallbacks(it) }"))
        assertTrue(source.contains("shadeContentRecheck?.let { ringRecheckHandler.removeCallbacks(it) }"))
        assertTrue(source.contains("ShadePolicy.nextSystemUiClass("))
    }

    @Test
    fun `the service wires shade collapse and non-essential call and media blocking to LockState`() {
        val source = source("apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        assertTrue(source.contains("ShadePolicy.shouldCollapse("))
        assertTrue(source.contains("locked = LockState.isActive(this)"))
        assertTrue(source.contains("callRinging = calls.isRinging()"))
        assertTrue(source.contains("performGlobalAction(GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE)"))
        // Mutant M4 (osra-security#33): omit LockState.isActive(this) from CallEnforcer / MediaEnforcer
        // and non-essential VoIP rings are not declined/covered while locked.
        val callBlock = source.substringAfter("CallEnforcer(").substringBefore("private val rulesChanged")
        assertTrue(callBlock.contains("LockState.isActive(this) || rules.evaluate(it) != RuleRepository.Decision.ALLOW"))
        val mediaBlock = source.substringAfter("MediaEnforcer(").substringBefore("private var loggedStartDecision")
        assertTrue(mediaBlock.contains("LockState.isActive(this) || rules.evaluate(it) != RuleRepository.Decision.ALLOW"))
    }

    @Test
    fun `AL01 - a locked shade gets two bounded tail pulses after the late one, on both trigger paths`() {
        // #741 AL01 (Antigravity's trace, board 7677951354): the shade was collapsed at 0, 250 and 700 ms
        // and then left alone; NotificationShade still had focus over LockActivity 8 s later. M6.
        val source = source("apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val tail = "scheduleShadeRecheck(delayMs = SHADE_TAIL_RECHECK_MS, slot = ShadePulse.TAIL)"
        val final = "scheduleShadeRecheck(delayMs = SHADE_FINAL_RECHECK_MS, slot = ShadePulse.FINAL)"
        assertEquals("the shade-open event and the ring-ended path both schedule the tail", 2, source.split(tail).size - 1)
        assertEquals(2, source.split(final).size - 1)
        // Bounded and ordered: no loop, the last pulse at 2 s.
        assertTrue(source.contains("internal const val SHADE_TAIL_RECHECK_MS = 1_200L"))
        assertTrue(source.contains("internal const val SHADE_FINAL_RECHECK_MS = 2_000L"))
        // Cancelled with the service like the other pulses, and gated by the same lock check when they fire.
        assertTrue(source.contains("shadeTailRecheck?.let { ringRecheckHandler.removeCallbacks(it) }"))
        assertTrue(source.contains("shadeFinalRecheck?.let { ringRecheckHandler.removeCallbacks(it) }"))
        assertTrue(source.contains("if (!ShadePolicy.shouldRecheck(isEffectiveLockActive(), calls.isRinging())) return@Runnable"))
        assertFalse("a pulse never schedules another pulse", source.substringAfter("private fun scheduleShadeRecheck(")
            .substringBefore("private fun shadePulse(").contains("scheduleShadeRecheck("))
    }

    @Test
    fun `AL01 follow-up - dismiss again after FINAL only while the shade holds focus, within the budget`() {
        assertTrue(ShadePolicy.shouldFollowUp(locked = true, callRinging = false, shadeFocused = true, followUpsDone = 0))
        assertTrue(
            ShadePolicy.shouldFollowUp(
                locked = true, callRinging = false, shadeFocused = true,
                followUpsDone = ShadePolicy.MAX_SHADE_FOLLOWUPS - 1,
            ),
        )
        // M7: the budget ends the chain.
        assertFalse(
            ShadePolicy.shouldFollowUp(
                locked = true, callRinging = false, shadeFocused = true,
                followUpsDone = ShadePolicy.MAX_SHADE_FOLLOWUPS,
            ),
        )
        // M7: a collapsed shade stops it at once.
        assertFalse(ShadePolicy.shouldFollowUp(locked = true, callRinging = false, shadeFocused = false, followUpsDone = 0))
        assertFalse(ShadePolicy.shouldFollowUp(locked = false, callRinging = false, shadeFocused = true, followUpsDone = 0))
        assertFalse(ShadePolicy.shouldFollowUp(locked = true, callRinging = true, shadeFocused = true, followUpsDone = 0))
        assertEquals(8, ShadePolicy.MAX_SHADE_FOLLOWUPS)
    }

    @Test
    fun `AL01 follow-up - FINAL or Lock focus loss starts it, it is state-checked, bounded and cancelled with the service`() {
        val source = source("apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        assertTrue(source.contains("if (slot == ShadePulse.FINAL) scheduleShadeFollowUp()"))
        val followUp = source.substringAfter("private fun scheduleShadeFollowUp() {")
            .substringBefore("private fun startShadeFollowUpOnLockFocusLoss()")
        assertTrue(followUp.contains("if (shadeFollowUp != null) return"))
        assertTrue(followUp.contains("val systemUiFocused = isSystemUiFocused()"))
        assertTrue(followUp.contains("val lockUnfocused = LockActivity.isShowing && lockFocus.lockUnfocused"))
        assertTrue(followUp.contains("shadeFocused = systemUiFocused || lockUnfocused"))
        assertTrue(followUp.contains("followUpsDone = shadeFollowUps"))
        assertTrue(followUp.contains("shadeFollowUps += 1"))
        assertTrue(followUp.contains("ringRecheckHandler.postDelayed(task, ShadePolicy.followUpDelayMs(shadeFollowUps))"))
        // A new shade episode gets a fresh budget only when no chain is running, on both trigger paths.
        assertEquals(3, source.split("if (shadeFollowUp == null) shadeFollowUps = 0").size - 1)
        // E06: Lock's own focus loss starts the chain without an immediate dismiss, and only while locked
        // with no ringing call.
        val focusLoss = source.substringAfter("private fun startShadeFollowUpOnLockFocusLoss() {")
            .substringBefore("private fun noteShade(")
        assertTrue(focusLoss.contains("if (!ShadePolicy.shouldRecheck(locked, calls.isRinging())) return"))
        assertTrue(focusLoss.contains("scheduleShadeFollowUp()"))
        assertFalse(focusLoss.contains("performGlobalAction("))
        val lockFocusDecl = source.substringAfter("private val lockFocus = LockFocusWatcher(")
            .substringBefore("private var ringWindowExpiry")
        assertTrue(lockFocusDecl.contains("onFocusLost = { startShadeFollowUpOnLockFocusLoss() }"))
        assertTrue(lockFocusDecl.contains("onFocusGained = { resetShadeEpisodeOnLockFocusGained() }"))
        assertTrue(source.contains("application.registerActivityLifecycleCallbacks(lockFocus)"))
        assertTrue(source.contains("application.unregisterActivityLifecycleCallbacks(lockFocus)"))
        val watcher = source("apps/child-android/app/src/main/java/com/familyshield/agent/services/LockFocusWatcher.kt")
        assertTrue(watcher.contains("if (closed || activity !is LockActivity || listeners.containsKey(activity)) return"))
        assertTrue(watcher.contains("lockUnfocused = !hasFocus"))
        assertTrue(watcher.contains("if (!hasFocus) onFocusLost()"))
        assertTrue(watcher.contains("removeOnWindowFocusChangeListener(listener)"))
        assertTrue(source.contains("shadeFollowUp?.let { ringRecheckHandler.removeCallbacks(it) }"))
        assertTrue(source.contains("internal const val SHADE_FOLLOWUP_MS = 1_000L"))
        val focused = source.substringAfter("private fun isSystemUiFocused()").substringBefore("private fun shadePulse(")
        assertTrue(focused.contains("AccessibilityWindowInfo.TYPE_SYSTEM"))
        assertTrue(focused.contains("window.isFocused"))
        assertTrue(focused.contains("pkg == ShadePolicy.SHADE_PACKAGE"))
    }

    @Test
    fun `AL01 E06 - a refused dismissal re-syncs the focused SystemUI panel, bounded and never over a protected screen`() {
        fun resync(
            followUps: Int = 2,
            dismissed: Boolean = false,
            shadeWindow: Boolean = true,
            lock: Boolean = true,
            keyguard: Boolean = false,
            done: Int = 0,
            sos: Boolean = false,
            inCall: Boolean = false,
            pinGate: Boolean = false,
            alarm: Boolean = false,
            homeFallbacks: Int = 0,
            hasPanelMarker: Boolean = true,
        ) = ShadePolicy.shouldResyncShade(
            followUpsDone = followUps,
            dismissed = dismissed,
            focusedShadeWindow = shadeWindow,
            lockShowing = lock,
            keyguardLocked = keyguard,
            resyncsDone = done,
            sosShowing = sos,
            inCall = inCall,
            pinGateShowing = pinGate,
            alarmRinging = alarm,
            homeFallbacksDone = homeFallbacks,
            hasPanelMarker = hasPanelMarker,
        )
        assertTrue(resync())
        assertTrue(resync(followUps = 5, done = 1))
        // osra-security#161 / AO02: never open the panel behind a non-shade system dialog.
        assertFalse("no resync expand when panel marker is absent (AO02)", resync(hasPanelMarker = false))
        // Ahmed 7988687523 point 3: once Home fallback ran in an episode, no further re-sync may reopen the shade.
        assertFalse("no re-sync after Home fallback in the same episode", resync(followUps = 5, done = 1, homeFallbacks = 1))
        assertFalse("the first follow-up only dismisses", resync(followUps = 1))
        assertFalse("not when SystemUI accepted the dismissal", resync(dismissed = true))
        assertFalse("not when the focused window is not SystemUI's panel", resync(shadeWindow = false))
        assertFalse("not when Lock is not on screen", resync(lock = false))
        assertFalse("never over a locked keyguard (#87)", resync(keyguard = true))
        assertFalse("bounded per episode", resync(followUps = 6, done = ShadePolicy.MAX_SHADE_RESYNCS))
        assertFalse("never over SOS", resync(sos = true))
        assertFalse("never during a call", resync(inCall = true))
        assertFalse("never over the PIN gate", resync(pinGate = true))
        assertFalse("never over the Ring alarm", resync(alarm = true))

        // Target identity: SystemUI's system window only; another SystemUI surface type, another package or an
        // unreadable (null) fact is no match.
        assertTrue(ShadePolicy.isFocusedShadeWindow(focusedIsSystemType = true, focusedRootPackage = ShadePolicy.SHADE_PACKAGE))
        assertFalse(ShadePolicy.isFocusedShadeWindow(focusedIsSystemType = false, focusedRootPackage = ShadePolicy.SHADE_PACKAGE))
        assertFalse(ShadePolicy.isFocusedShadeWindow(focusedIsSystemType = true, focusedRootPackage = "com.example.app"))
        assertFalse(ShadePolicy.isFocusedShadeWindow(focusedIsSystemType = null, focusedRootPackage = ShadePolicy.SHADE_PACKAGE))
        assertFalse(ShadePolicy.isFocusedShadeWindow(focusedIsSystemType = true, focusedRootPackage = null))

        // osra-security#160: call state from the audio mode; unknown is a call.
        assertFalse(ShadePolicy.callBlocksShadeResync(audioModeNormal = true, ringing = false))
        assertTrue(ShadePolicy.callBlocksShadeResync(audioModeNormal = false, ringing = false))
        assertTrue(ShadePolicy.callBlocksShadeResync(audioModeNormal = null, ringing = false))
        assertTrue(ShadePolicy.callBlocksShadeResync(audioModeNormal = true, ringing = true))
        // osra-security#163: no keyguard service and a thrown read both arrive as null and count as locked.
        assertTrue("no service / failed read", ShadePolicy.keyguardLockedOrUnknown(null))
        assertTrue(ShadePolicy.keyguardLockedOrUnknown(true))
        assertFalse(ShadePolicy.keyguardLockedOrUnknown(false))
        fun dismissAfter(
            expand: Boolean = true,
            locked: Boolean = true,
            keyguard: Boolean = false,
            sos: Boolean = false,
            inCall: Boolean = false,
            pinGate: Boolean = false,
            alarm: Boolean = false,
        ) = ShadePolicy.shouldDismissAfterResync(expand, locked, keyguard, sos, inCall, pinGate, alarm)
        assertTrue(dismissAfter())
        assertFalse("a refused expand arms nothing", dismissAfter(expand = false))
        assertFalse("Lock ended meanwhile", dismissAfter(locked = false))
        assertFalse("keyguard locked (or unknown) meanwhile", dismissAfter(keyguard = true))
        assertFalse("SOS opened meanwhile", dismissAfter(sos = true))
        assertFalse("a call started meanwhile, or call state unknown", dismissAfter(inCall = true))
        assertFalse("PIN gate opened meanwhile", dismissAfter(pinGate = true))
        assertFalse("Ring alarm started meanwhile", dismissAfter(alarm = true))
        fun collapse(refused: Boolean = true, clear: Boolean = true, lock: Boolean = true) =
            ShadePolicy.shouldCollapseShadeNode(refused, clear, lock)
        assertTrue(collapse())
        assertFalse("the dismissal worked (or was not tried)", collapse(refused = false))
        assertFalse("a veto became active", collapse(clear = false))
        assertFalse("Lock is not showing", collapse(lock = false))
        val ui = ShadePolicy.SHADE_PACKAGE
        val marker = "com.android.systemui:id/notification_panel"
        assertTrue(ShadePolicy.isPanelMarker(marker))
        assertFalse("unknown SystemUI id", ShadePolicy.isPanelMarker("com.android.systemui:id/qs_frame"))
        assertFalse("no id reported", ShadePolicy.isPanelMarker(null))
        assertTrue("marked panel", ShadePolicy.isPanelCollapseTarget(true, true, 100, ui))
        assertTrue("exactly half the window", ShadePolicy.isPanelCollapseTarget(true, true, 50, ui))
        // osra-security#161 negative control: same package, geometry and action, differing only in identity.
        assertFalse("unmarked large collapsible SystemUI node", ShadePolicy.isPanelCollapseTarget(false, true, 100, ui))
        assertFalse("small node", ShadePolicy.isPanelCollapseTarget(true, true, 49, ui))
        assertFalse("offers no collapse", ShadePolicy.isPanelCollapseTarget(true, false, 100, ui))
        assertFalse("another package", ShadePolicy.isPanelCollapseTarget(true, true, 100, "com.example.other"))
        assertFalse("unreadable package", ShadePolicy.isPanelCollapseTarget(true, true, 100, null))
        assertEquals(40, ShadePolicy.MAX_COLLAPSE_SCAN_NODES)
        // #741 E06 diagnostics: action ids only, sorted, de-duplicated and capped.
        assertEquals("unreadable", ShadePolicy.actionIdsForTrace(null))
        assertEquals("none", ShadePolicy.actionIdsForTrace(emptyList()))
        assertEquals("4+8+4096", ShadePolicy.actionIdsForTrace(listOf(4096, 8, 4, 8)))
        assertEquals(ShadePolicy.MAX_TRACE_ACTION_IDS, ShadePolicy.actionIdsForTrace((1..30).toList()).split("+").size)
        assertEquals(2, ShadePolicy.SHADE_RESYNC_FROM_FOLLOWUP)
        assertEquals(2, ShadePolicy.MAX_SHADE_RESYNCS)

        val source = source("apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val followUp = source.substringAfter("private fun scheduleShadeFollowUp() {")
            .substringBefore("private fun startShadeFollowUpOnLockFocusLoss()")
        assertTrue(followUp.contains("if (shadeFollowUps == 0) shadeResyncs = 0"))
        assertTrue(followUp.contains("ShadePolicy.shouldResyncShade("))
        assertTrue(followUp.contains("dismissed = dismissed"))
        assertTrue(followUp.contains("focusedShadeWindow = focusedShadeWindow"))
        assertTrue(followUp.contains("hasPanelMarker = hasPanelMarker"))
        assertTrue(followUp.contains("readFocusedShadePanelMarker()"))
        assertTrue(followUp.contains("focused.type == AccessibilityWindowInfo.TYPE_SYSTEM"))
        assertTrue(followUp.contains("root.packageName?.toString()"))
        assertTrue(followUp.contains("resyncsDone = shadeResyncs"))
        assertTrue(followUp.contains("homeFallbacksDone = shadeHomeFallbacks"))
        assertTrue(followUp.contains("sosShowing = SosActivity.isOpenOrOpening"))
        assertTrue(followUp.contains("pinGateShowing = GuardGateState.showing"))
        assertTrue(followUp.contains("alarmRinging = Ringer.isRinging"))
        assertTrue(followUp.contains("val audioModeNormal = shadeAudioModeNormal()"))
        assertTrue(source.contains("}.getOrNull()?.let { it == android.media.AudioManager.MODE_NORMAL }"))
        // osra-security#162: the shipping trace holds no window title or other app's package name, and an
        // unreadable keyguard counts as locked.
        assertFalse(followUp.contains("title="))
        assertFalse(followUp.contains("root=\$focusedRootPackage"))
        assertTrue(followUp.contains("val keyguardLocked = shadeKeyguardLocked()"))
        assertTrue(
            source.contains(
                "private fun shadeKeyguardLocked(): Boolean = ShadePolicy.keyguardLockedOrUnknown(\n" +
                    "        runCatching { getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked }.getOrNull(),",
            ),
        )
        assertFalse("no READ_PHONE_STATE read (osra-security#160)", followUp.contains("isInCall"))
        // osra-security#161: no global BACK; the last step is a node-scoped collapse inside SystemUI's focused window.
        assertFalse("no global BACK (osra-security#161)", followUp.contains("GLOBAL_ACTION_BACK"))
        assertTrue(followUp.contains("ShadePolicy.shouldCollapseShadeNode("))
        assertTrue(followUp.contains("dismissRefused = again == false,"))
        assertTrue(followUp.contains("vetoesClear = go2,"))
        assertTrue(followUp.contains("lockShowing = LockActivity.isShowing,"))
        assertTrue(followUp.contains("val collapseResult = if (collapse) collapseShadePanelNode() else null"))
        assertTrue(followUp.contains("if (collapseResult != null) noteShade(\"resync \$collapseResult\")"))
        assertTrue(followUp.contains("val panelCollapsed = collapseResult?.startsWith(\"collapse=true\") == true"))
        assertTrue(followUp.contains("if (again == false) tryShadeHomeFallback(dismissRefused = true, panelCollapsed = panelCollapsed)"))
        assertTrue(followUp.contains("if (!isShade) return \"collapse=notShade\""))
        assertTrue(followUp.contains("ShadePolicy.isPanelMarker(id)"))
        assertTrue(followUp.contains("val target = panel ?: return \"collapse=noMarker scanned=\${acquired.size}\""))
        assertTrue(followUp.contains("ShadePolicy.isPanelCollapseTarget(true, offers, areaPct, pkg)"))
        assertTrue(followUp.contains("ShadePolicy.actionIdsForTrace(runCatching { target.actionList.map { it.id } }.getOrNull())"))
        assertFalse("no action labels in the trace", followUp.contains("it.label"))
        assertTrue(followUp.contains("target.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_COLLAPSE.id)"))
        // Every acquired handle (root, visited, queued) shares one budget and one cleanup.
        assertTrue(followUp.contains("if (acquired.size >= ShadePolicy.MAX_COLLAPSE_SCAN_NODES) break"))
        assertTrue(followUp.contains("acquired.add(root)"))
        assertTrue(followUp.contains("} finally {\n            acquired.forEach { runCatching { it.recycle() } }"))
        assertTrue(followUp.indexOf("acquired.add(root)") < followUp.indexOf("if (!isShade) return"))
        assertTrue(
            followUp.indexOf("if (!isShade) return") <
                followUp.indexOf("target.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_COLLAPSE.id)"),
        )
        assertFalse("no Lock re-raise", followUp.contains("FLAG_ACTIVITY_REORDER_TO_FRONT"))
        assertTrue(followUp.contains("performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)"))
        assertTrue(followUp.contains("ShadePolicy.SHADE_RESYNC_DISMISS_MS"))
        assertTrue(followUp.indexOf("if (!go) return@Runnable") < followUp.indexOf("ShadePolicy.shouldResyncShade("))
        assertTrue(
            followUp.indexOf("ShadePolicy.shouldResyncShade(") <
                followUp.indexOf("performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)"),
        )
        // osra-security#163: the delayed dismiss is armed only after an accepted expand, re-checks every veto on fresh
        // state at run time, and is cancelled with the service.
        assertTrue(followUp.contains("if (expanded) {"))
        assertTrue(followUp.indexOf("if (expanded) {") < followUp.indexOf("ringRecheckHandler.postDelayed(dismissAfter"))
        assertTrue(followUp.contains("ShadePolicy.shouldDismissAfterResync("))
        assertTrue(followUp.contains("keyguardLocked = shadeKeyguardLocked(),"))
        assertTrue(followUp.contains("inCall = ShadePolicy.callBlocksShadeResync(shadeAudioModeNormal(), nowRinging),"))
        assertTrue(source.contains("shadeResyncDismiss?.let { ringRecheckHandler.removeCallbacks(it) }\n        shadeResyncDismiss = null"))
    }

    @Test
    fun `AL01 E06 - API 34 Home fallback requires build switch, positive panel marker, absent action 15, fresh vetoes, and single attempt`() {
        // Mutants (osra-security#161 / Ahmed 7986436863 & 7988687523): removing any single gate or veto below must fail this test.
        fun fallback(
            buildSwitch: Boolean = true,
            apiLevel: Int = ShadePolicy.SHADE_HOME_FALLBACK_API,
            dismissRefused: Boolean = true,
            panelCollapsed: Boolean = false,
            done: Int = 0,
            focusedShadeWindow: Boolean? = true,
            hasPanelMarker: Boolean? = true,
            hasAction15: Boolean? = false,
            locked: Boolean = true,
            lockShowing: Boolean = true,
            keyguardLocked: Boolean = false,
            sosShowing: Boolean = false,
            inCall: Boolean = false,
            pinGateShowing: Boolean = false,
            alarmRinging: Boolean = false,
        ) = ShadePolicy.shouldFallbackHomeForShade(
            buildSwitchEnabled = buildSwitch,
            apiLevel = apiLevel,
            dismissRefused = dismissRefused,
            panelCollapsed = panelCollapsed,
            homeFallbacksDone = done,
            focusedShadeWindow = focusedShadeWindow,
            hasPanelMarker = hasPanelMarker,
            hasDismissAction15 = hasAction15,
            locked = locked,
            lockShowing = lockShowing,
            keyguardLocked = keyguardLocked,
            sosShowing = sosShowing,
            inCall = inCall,
            pinGateShowing = pinGateShowing,
            alarmRinging = alarmRinging,
        )

        assertTrue("positive case: all gates clear on API 34", fallback())
        assertEquals(34, ShadePolicy.SHADE_HOME_FALLBACK_API)
        assertEquals(1, ShadePolicy.MAX_SHADE_HOME_FALLBACKS)

        // Build-time constant off (release build), API version boundaries, and successful node collapse.
        assertFalse("release build switch off must never press Home", fallback(buildSwitch = false))
        assertFalse("API 33 must not use API 34 Home fallback", fallback(apiLevel = 33))
        assertFalse("API 35 must not use API 34 Home fallback", fallback(apiLevel = 35))
        assertFalse("accepted dismissal must not press Home", fallback(dismissRefused = false))
        assertFalse("successful panel node collapse must skip Home (Ahmed point 4)", fallback(panelCollapsed = true))
        assertFalse("at most one attempt per shade episode", fallback(done = ShadePolicy.MAX_SHADE_HOME_FALLBACKS))

        // Falsifiers (Ahmed 7986026422 & 7986436863): focused non-shade SystemUI window, action 15 present,
        // or any unreadable read must produce zero Home calls.
        assertFalse("focused non-shade SystemUI window (no panel marker)", fallback(hasPanelMarker = false))
        assertFalse("focused non-SystemUI window", fallback(focusedShadeWindow = false))
        assertFalse("action 15 present must never press Home", fallback(hasAction15 = true))
        assertFalse("unreadable focused window must fail closed", fallback(focusedShadeWindow = null))
        assertFalse("unreadable panel marker must fail closed", fallback(hasPanelMarker = null))
        assertFalse("unreadable systemActions must fail closed", fallback(hasAction15 = null))

        // Every veto must individually block Home so SOS, PIN gate, Ring, calls, and keyguard stay untouched.
        assertFalse("unlocked device must not press Home", fallback(locked = false))
        assertFalse("Lock not showing must not press Home", fallback(lockShowing = false))
        assertFalse("locked keyguard must not press Home", fallback(keyguardLocked = true))
        assertFalse("SOS showing must not press Home", fallback(sosShowing = true))
        assertFalse("active or unknown call must not press Home", fallback(inCall = true))
        assertFalse("PIN gate showing must not press Home", fallback(pinGateShowing = true))
        assertFalse("Ring alarm showing must not press Home", fallback(alarmRinging = true))
    }

    @Test
    fun `AL01 E06 - call-time Home dispatcher re-reads live vetoes between refused dismissal and press`() {
        // Ahmed 7988687523 point 5: prove on the real callable dispatch path that a veto activating
        // after the refused dismissal (or any falsifier) produces zero Home calls.
        var locked = true
        var lockShowing = true
        var keyguardLocked = false
        var sosShowing = false
        var inCall = false
        var pinGateShowing = false
        var alarmRinging = false
        var focusedAndMarker: Pair<Boolean?, Boolean?> = true to true
        var hasAction15: Boolean? = false
        var homeCalls = 0
        var beforeCalls = 0

        fun dispatch(
            buildSwitch: Boolean = true,
            apiLevel: Int = 34,
            dismissRefused: Boolean = true,
            panelCollapsed: Boolean = false,
            done: Int = 0,
        ): Boolean? = ShadePolicy.executeShadeHomeFallback(
            buildSwitchEnabled = buildSwitch,
            apiLevel = apiLevel,
            dismissRefused = dismissRefused,
            panelCollapsed = panelCollapsed,
            homeFallbacksDone = done,
            readFocusedShadeAndMarker = { focusedAndMarker },
            readHasDismissAction15 = { hasAction15 },
            readLocked = { locked },
            readLockShowing = { lockShowing },
            readKeyguardLocked = { keyguardLocked },
            readSosShowing = { sosShowing },
            readInCall = { inCall },
            readPinGateShowing = { pinGateShowing },
            readAlarmRinging = { alarmRinging },
            onBeforePerformHome = { beforeCalls += 1 },
            performHome = { homeCalls += 1; true },
        )

        // Late SOS activation between refused dismissal and Home press stops Home.
        sosShowing = true
        assertNull(dispatch())
        assertEquals("SOS active at press time must produce 0 Home calls", 0, homeCalls)
        sosShowing = false

        // Every remaining veto flipping live before press time stops Home.
        locked = false; assertNull(dispatch()); locked = true
        lockShowing = false; assertNull(dispatch()); lockShowing = true
        keyguardLocked = true; assertNull(dispatch()); keyguardLocked = false
        inCall = true; assertNull(dispatch()); inCall = false
        pinGateShowing = true; assertNull(dispatch()); pinGateShowing = false
        alarmRinging = true; assertNull(dispatch()); alarmRinging = false
        assertEquals("no vetoed case may ever invoke performHome", 0, homeCalls)

        // Falsifiers and non-eligible cases produce 0 Home calls.
        focusedAndMarker = true to false; assertNull(dispatch())
        focusedAndMarker = null to null; assertNull(dispatch())
        focusedAndMarker = true to true
        hasAction15 = true; assertNull(dispatch())
        hasAction15 = null; assertNull(dispatch())
        hasAction15 = false
        assertNull(dispatch(panelCollapsed = true))
        assertNull(dispatch(buildSwitch = false))
        assertNull(dispatch(apiLevel = 33))
        assertNull(dispatch(apiLevel = 35))
        assertNull(dispatch(done = 1))
        assertEquals("no falsifier or blocked condition may invoke performHome", 0, homeCalls)
        assertEquals(0, beforeCalls)

        // Positive control: all fresh reads clear -> dispatches Home exactly once.
        assertEquals(true, dispatch())
        assertEquals(1, beforeCalls)
        assertEquals(1, homeCalls)
    }

    @Test
    fun `AL01 E06 - release build hard-pins Home fallback off and service wires every fresh gate`() {
        // Mutant: enabling SHADE_HOME_FALLBACK_ENABLED in release or dropping BuildConfig.DEBUG / positive gates
        // must fail this test immediately (osra-security#161).
        val gradle = source("apps/child-android/app/build.gradle.kts")
        val defaultBlock = gradle.substringAfter("defaultConfig {").substringBefore("signingConfigs {")
        assertTrue(
            "defaultConfig must declare SHADE_HOME_FALLBACK_ENABLED false",
            defaultBlock.contains("buildConfigField(\"boolean\", \"SHADE_HOME_FALLBACK_ENABLED\", \"false\")"),
        )
        val releaseBlock = gradle.substringAfter("buildTypes {").substringAfter("release {").substringBefore("debug {")
        assertTrue(
            "release build type must hard-pin SHADE_HOME_FALLBACK_ENABLED false",
            releaseBlock.contains("buildConfigField(\"boolean\", \"SHADE_HOME_FALLBACK_ENABLED\", \"false\")"),
        )
        assertFalse(
            "release build type must never read OSRA_SHADE_HOME_FALLBACK or osra.shadeHomeFallback",
            releaseBlock.contains("SHADE_HOME_FALLBACK") &&
                (releaseBlock.contains("OSRA_SHADE_HOME_FALLBACK") || releaseBlock.contains("osra.shadeHomeFallback")),
        )

        val service = source("apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val homeBlock = service.substringAfter("private fun tryShadeHomeFallback(dismissRefused: Boolean, panelCollapsed: Boolean) {")
            .substringBefore("private fun readHasDismissAction15()")
        assertTrue(service.contains("if (shadeFollowUps == 0) shadeHomeFallbacks = 0"))
        assertTrue(homeBlock.contains("ShadePolicy.executeShadeHomeFallback("))
        assertTrue(homeBlock.contains("buildSwitchEnabled = BuildConfig.SHADE_HOME_FALLBACK_ENABLED && BuildConfig.DEBUG,"))
        assertTrue(homeBlock.contains("apiLevel = Build.VERSION.SDK_INT,"))
        assertTrue(homeBlock.contains("panelCollapsed = panelCollapsed,"))
        assertTrue(homeBlock.contains("readFocusedShadeAndMarker = { readFocusedShadePanelMarker() },"))
        assertTrue(homeBlock.contains("readHasDismissAction15 = { readHasDismissAction15() },"))
        assertTrue(homeBlock.contains("readLocked = { isEffectiveLockActive() },"))
        assertTrue(homeBlock.contains("readLockShowing = { LockActivity.isShowing },"))
        assertTrue(homeBlock.contains("readKeyguardLocked = { shadeKeyguardLocked() },"))
        assertTrue(homeBlock.contains("readSosShowing = { emergencyScreenOpen() },"))
        assertTrue(homeBlock.contains("readInCall = { ShadePolicy.callBlocksShadeResync(shadeAudioModeNormal(), calls.isRinging()) },"))
        assertTrue(homeBlock.contains("readPinGateShowing = { GuardGateState.showing },"))
        assertTrue(homeBlock.contains("readAlarmRinging = { Ringer.isRinging },"))
        assertTrue(homeBlock.contains("shadeHomeFallbacks += 1"))
        assertTrue(homeBlock.contains("performHome = { performGlobalAction(GLOBAL_ACTION_HOME) },"))
        assertTrue(homeBlock.contains("ShadePolicy.isPanelMarker(id)"))
        assertTrue(homeBlock.contains("acquired.forEach { runCatching { it.recycle() } }"))
        assertTrue(homeBlock.contains("if (homeSent) onShadeHomeFallbackDispatched()"))
        assertTrue(
            "post-Home Lock schedule must arm before debug post-call trace IPC",
            homeBlock.indexOf("if (homeSent) onShadeHomeFallbackDispatched()") <
                homeBlock.indexOf("recordE06HomeFallbackPostCall("),
        )
        assertTrue(service.contains("ShadePolicy.SHADE_POST_HOME_RAISE_DELAY_MS"))
        assertTrue(service.contains("ShadePolicy.SHADE_POST_HOME_RECHECK_1_MS"))
        assertTrue(service.contains("ShadePolicy.SHADE_POST_HOME_RECHECK_2_MS"))
        assertTrue(service.contains("cancelPostHomeLockRechecks()"))
        assertTrue(service.contains("ShadePolicy.shouldRaiseLockAfterShadeHome("))
        assertTrue(service.contains("ShadePolicy.shouldRecheckRaiseLockAfterShadeHome("))
        assertTrue(service.contains("E06ShadeDiagnostics.TraceSlot.POST_HOME_LOCK_RAISE"))
        assertTrue(service.contains("E06ShadeDiagnostics.TraceSlot.POST_HOME_RECHECK_OK"))
        assertTrue(service.contains("E06ShadeDiagnostics.TraceSlot.POST_HOME_RECHECK_RAISE"))
        // Mutant: omitting onFocusGained episode reset lets a new shade pull within 1 s inherit
        // homeFallbacksDone=1 from the previous episode -> fails this wiring check.
        assertTrue(service.contains("onFocusGained = { resetShadeEpisodeOnLockFocusGained() }"))
        val resetBlock = service.substringAfter("private fun resetShadeEpisodeOnLockFocusGained() {")
            .substringBefore("private fun noteShade(")
        assertTrue(resetBlock.contains("ShadePolicy.shouldResetShadeEpisode("))
        assertTrue(resetBlock.contains("isAnyShadePanelWindowPresent()"))
        assertTrue(resetBlock.contains("shadeFollowUp = null"))
        assertTrue(resetBlock.contains("shadeFollowUps = 0"))
        assertTrue(resetBlock.contains("shadeResyncs = 0"))
        assertTrue(resetBlock.contains("shadeHomeFallbacks = 0"))
        // Mutant: stamping lastReraiseMs = System.currentTimeMillis() in raiseLockForShadeHome triggers
        // LockEnforcementPolicy.RERAISE_DEBOUNCE_MS (700 ms) right when the launcher surfaces after a
        // late-landing Home -> fails this check.
        val raiseHomeBlock = service.substringAfter("private fun raiseLockForShadeHome(")
            .substringBefore("private fun recordE06PostHomeSlot(")
        assertTrue(raiseHomeBlock.contains("lastReraiseMs = 0L"))
        assertFalse(raiseHomeBlock.contains("lastReraiseMs = System.currentTimeMillis()"))
    }

    @Test
    fun `AL01 E06 - post-Home slow watch keeps looking until Lock has focus and immediate raise plus recheck obey every veto`() {
        // Mutants (osra-security#161):
        // - Stopping follow-ups at MAX_SHADE_FOLLOWUPS after Home fallback ran -> post-Home slow watch assertion fails.
        // - Keeping fast 1s cadence past MAX_SHADE_FOLLOWUPS -> followUpDelayMs assertion fails.
        // - Dropping any veto in shouldRaiseLockAfterShadeHome or raising when Lock already holds focus -> fails below.
        assertTrue(
            "after Home fallback ran, keep watching slowly while Lock lacks focus",
            ShadePolicy.shouldFollowUp(
                locked = true,
                callRinging = false,
                shadeFocused = true,
                followUpsDone = ShadePolicy.MAX_SHADE_FOLLOWUPS + 5,
                homeFallbacksDone = 1,
            ),
        )
        assertFalse(
            "slow watch stops immediately once Lock regains focus",
            ShadePolicy.shouldFollowUp(
                locked = true,
                callRinging = false,
                shadeFocused = false,
                followUpsDone = ShadePolicy.MAX_SHADE_FOLLOWUPS + 5,
                homeFallbacksDone = 1,
            ),
        )
        assertFalse(
            "slow watch stops when Lock ends",
            ShadePolicy.shouldFollowUp(
                locked = false,
                callRinging = false,
                shadeFocused = true,
                followUpsDone = ShadePolicy.MAX_SHADE_FOLLOWUPS + 5,
                homeFallbacksDone = 1,
            ),
        )
        assertEquals(ShadePolicy.SHADE_FOLLOWUP_INTERVAL_MS, ShadePolicy.followUpDelayMs(0))
        assertEquals(ShadePolicy.SHADE_FOLLOWUP_INTERVAL_MS, ShadePolicy.followUpDelayMs(ShadePolicy.MAX_SHADE_FOLLOWUPS - 1))
        assertEquals(ShadePolicy.SHADE_SLOW_FOLLOWUP_MS, ShadePolicy.followUpDelayMs(ShadePolicy.MAX_SHADE_FOLLOWUPS))
        assertTrue(ShadePolicy.SHADE_SLOW_FOLLOWUP_MS > ShadePolicy.SHADE_FOLLOWUP_INTERVAL_MS)

        // Immediate post-Home Lock raise obeys every veto.
        assertTrue(ShadePolicy.shouldRaiseLockAfterShadeHome(true, false, false, false, false, false))
        assertFalse(ShadePolicy.shouldRaiseLockAfterShadeHome(false, false, false, false, false, false))
        assertFalse(ShadePolicy.shouldRaiseLockAfterShadeHome(true, true, false, false, false, false))
        assertFalse(ShadePolicy.shouldRaiseLockAfterShadeHome(true, false, true, false, false, false))
        assertFalse(ShadePolicy.shouldRaiseLockAfterShadeHome(true, false, false, true, false, false))
        assertFalse(ShadePolicy.shouldRaiseLockAfterShadeHome(true, false, false, false, true, false))
        assertFalse(ShadePolicy.shouldRaiseLockAfterShadeHome(true, false, false, false, false, true))

        // Post-Home recheck skips raise once Lock holds focus and shade is closed; re-raises if Lock was buried.
        assertFalse(
            "no redundant raise when Lock already has focus and shade is closed",
            ShadePolicy.shouldRecheckRaiseLockAfterShadeHome(
                lockHasFocus = true, shadeFocused = false,
                locked = true, keyguardLocked = false, sosShowing = false,
                inCall = false, pinGateShowing = false, alarmRinging = false,
            ),
        )
        assertTrue(
            "late-landing Home buried Lock -> re-raise once more",
            ShadePolicy.shouldRecheckRaiseLockAfterShadeHome(
                lockHasFocus = false, shadeFocused = false,
                locked = true, keyguardLocked = false, sosShowing = false,
                inCall = false, pinGateShowing = false, alarmRinging = false,
            ),
        )
        assertFalse(
            "SOS opening during post-Home recheck blocks re-raise",
            ShadePolicy.shouldRecheckRaiseLockAfterShadeHome(
                lockHasFocus = false, shadeFocused = false,
                locked = true, keyguardLocked = false, sosShowing = true,
                inCall = false, pinGateShowing = false, alarmRinging = false,
            ),
        )
    }

    @Test
    fun `AL01 E06 - LockFocusWatcher fires onFocusGained to close shade episode and stops after close`() {
        // Mutant: omitting `else onFocusGained()` or ignoring `closed` in LockFocusWatcher.onLockFocusChanged -> fails RED.
        var lost = 0
        var gained = 0
        val watcher = com.familyshield.agent.services.LockFocusWatcher(
            onFocusLost = { lost += 1 },
            onFocusGained = { gained += 1 },
        )
        watcher.onLockFocusChanged(false)
        assertTrue(watcher.lockUnfocused)
        assertEquals(1, lost)
        assertEquals(0, gained)

        watcher.onLockFocusChanged(true)
        assertFalse(watcher.lockUnfocused)
        assertEquals(1, lost)
        assertEquals(1, gained)

        watcher.close()
        watcher.onLockFocusChanged(false)
        watcher.onLockFocusChanged(true)
        assertEquals(1, lost)
        assertEquals(1, gained)

        // Mutant: resetting the episode while a shade panel is still present (true) or unreadable (null)
        // would let Home fire repeatedly in the same episode -> fails these fail-closed assertions.
        assertTrue(ShadePolicy.shouldResetShadeEpisode(lockHasFocus = true, panelWindowPresent = false))
        assertFalse(ShadePolicy.shouldResetShadeEpisode(lockHasFocus = true, panelWindowPresent = true))
        assertFalse(ShadePolicy.shouldResetShadeEpisode(lockHasFocus = true, panelWindowPresent = null))
        assertFalse(ShadePolicy.shouldResetShadeEpisode(lockHasFocus = false, panelWindowPresent = false))
    }

    @Test
    fun `after the wait for a dialer Home is pressed only on an open panel and only when Lock may come up`() {
        var homeCalls = 0
        fun press(
            switch: Boolean = true,
            api: Int = 34,
            panel: Pair<Boolean?, Boolean?> = true to true,
            mayRaise: Boolean = true,
            accepted: Boolean = true,
        ) = ShadePolicy.executeHomeBeforeLock(switch, api, { panel }, { mayRaise }, { homeCalls += 1; accepted })

        assertNull(press(switch = false))
        assertNull(press(api = 33))
        assertNull(press(api = 35))
        for (panel in listOf(false to false, true to false, true to null, null to null)) assertNull(press(panel = panel))
        assertNull("SOS, a call, the PIN page or a ring came up", press(mayRaise = false))
        assertEquals(0, homeCalls)
        assertEquals(true, press())
        assertEquals("Android refused, so Lock opens as before", false, press(accepted = false))
        assertEquals(2, homeCalls)
    }

    @Test
    fun `Home before Lock belongs to the wait for the dialer and asks every veto`() {
        val service = source("apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val body = service.substringAfter("private fun homeBeforeLock(): Boolean {").substringBefore("\n    }")
        for (veto in listOf(
            "SHADE_HOME_FALLBACK_ENABLED && BuildConfig.DEBUG", "emergencyScreenOpen()", "callBlocksShadeResync(", "GuardGateState.showing",
            "Ringer.isRinging", "shadeKeyguardLocked()", "isEffectiveLockActive()", "onShadeHomeFallbackDispatched()",
            "val now = windowSnapshot()", "!LockEnforcementPolicy.hasCallOrEmergencyWindow(now,", "!dialerBehindPanel(now)",
        )) assertTrue(veto, body.contains(veto))
        assertEquals("one caller", 1, service.split("if (afterDialerWait && homeBeforeLock()) return").size - 1)
        val check = service.substringAfter("private val dialerCheck = Runnable {").substringBefore("\n    }")
        assertTrue(check.contains("afterDialerWait = true") && check.contains("afterDialerWait = false"))
    }

    private fun source(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("not found from ${System.getProperty("user.dir")}: $relative")
    }
}
