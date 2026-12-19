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
        assertTrue(followUp.contains("ringRecheckHandler.postDelayed(task, SHADE_FOLLOWUP_MS)"))
        // A new shade episode gets a fresh budget only when no chain is running, on both trigger paths.
        assertEquals(3, source.split("if (shadeFollowUp == null) shadeFollowUps = 0").size - 1)
        // E06: Lock's own focus loss starts the chain without an immediate dismiss, and only while locked
        // with no ringing call.
        val focusLoss = source.substringAfter("private fun startShadeFollowUpOnLockFocusLoss() {")
            .substringBefore("private fun noteShade(")
        assertTrue(focusLoss.contains("if (!ShadePolicy.shouldRecheck(locked, calls.isRinging())) return"))
        assertTrue(focusLoss.contains("scheduleShadeFollowUp()"))
        assertFalse(focusLoss.contains("performGlobalAction("))
        assertTrue(source.contains("LockFocusWatcher(onFocusLost = { startShadeFollowUpOnLockFocusLoss() })"))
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
        )
        assertTrue(resync())
        assertTrue(resync(followUps = 5, done = 1))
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
        assertTrue(followUp.contains("it.type == AccessibilityWindowInfo.TYPE_SYSTEM"))
        assertTrue(followUp.contains("focused?.root?.packageName"))
        assertTrue(followUp.contains("resyncsDone = shadeResyncs"))
        assertTrue(followUp.contains("sosShowing = SosActivity.isShowing"))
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
        assertTrue(followUp.contains("if (collapse) noteShade(\"resync \${collapseShadePanelNode()}\")"))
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
    fun `AL01 E06 diagnostics - first event survives a full buffer, reset isolates tests, and tokens stay allowlisted`() {
        // Mutant M10 (#741 E06): drop firstEntry pinning in ShadePolicy.TraceBuffer -> overflowing the
        // tail evicts the initial trigger event so the start of the shade episode is lost.
        val buffer = ShadePolicy.TraceBuffer(maxTail = 3)
        buffer.record(1_000L, "trigger:windowState dismissed=true")
        buffer.record(1_135L, "lockFocusLost locked=true ringing=false")
        buffer.record(1_250L, "pulse:STATE dismissed=false")
        buffer.record(1_700L, "pulse:LATE dismissed=false")
        buffer.record(2_200L, "pulse:TAIL dismissed=false")
        buffer.record(3_000L, "pulse:FINAL dismissed=false")

        val snap = buffer.snapshot()
        assertTrue("first event must survive overflow: $snap", snap.contains("first=[1000 trigger:windowState dismissed=true]"))
        assertTrue("dropped count must be recorded: $snap", snap.contains("dropped=2"))
        assertTrue("tail keeps newest 3 entries: $snap", snap.contains("tail=[1700 pulse:LATE dismissed=false | 2200 pulse:TAIL dismissed=false | 3000 pulse:FINAL dismissed=false]"))
        assertFalse("evicted middle entries are not in tail", snap.contains("1135 lockFocusLost"))

        // Reset isolates the current test so the next test pins its own first event.
        assertEquals("", buffer.reset())
        buffer.record(5_000L, "trigger:ringEnd dismissed=false")
        assertEquals("5000 trigger:ringEnd dismissed=false", buffer.snapshot())

        // Allowlist strips newlines and unexpected punctuation so no raw system/user strings enter.
        val sanitized = ShadePolicy.sanitizeTraceEntry("trigger:windowState\ndismissed=true;\"raw\"<>")
        assertFalse(sanitized.contains("\n"))
        assertFalse(sanitized.contains(";"))
        assertFalse(sanitized.contains("\""))
    }

    @Test
    fun `AL01 E06 diagnostics - each dismiss action runs exactly once and records trigger type and boolean result`() {
        // Mutant M11 (#741 E06): invoke dismiss() twice (e.g. once for action and once for logging) ->
        // calls != 1 fails immediately; omitting boolean result fails recorded entry assertion.
        var trueCalls = 0
        val recorded = mutableListOf<String>()
        val r1 = ShadePolicy.runDismissAndRecord(
            trigger = "trigger:windowState",
            dismiss = {
                trueCalls += 1
                true
            },
            record = { recorded.add(it) },
        )
        assertTrue(r1)
        assertEquals(1, trueCalls)
        assertEquals(listOf("trigger:windowState dismissed=true"), recorded)

        var falseCalls = 0
        val r2 = ShadePolicy.runDismissAndRecord(
            trigger = "trigger:ringEnd",
            dismiss = {
                falseCalls += 1
                false
            },
            record = { recorded.add(it) },
        )
        assertFalse(r2)
        assertEquals(1, falseCalls)
        assertEquals("trigger:ringEnd dismissed=false", recorded.last())

        // Wiring check: all three fixed dismiss sites use runDismissAndRecord with distinct trigger types,
        // monotonic elapsedRealtime timestamps, and LockEscapeInstrumentedTest resets & logs pass/fail traces.
        val service = source("apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        assertEquals(3, service.split("ShadePolicy.runDismissAndRecord(").size - 1)
        assertTrue(service.contains("trigger = \"trigger:windowState\""))
        assertTrue(service.contains("trigger = \"trigger:ringEnd\""))
        assertTrue(service.contains("trigger = \"pulse:\$slot\""))
        assertTrue(service.contains("shadeTrace.record(SystemClock.elapsedRealtime(), entry)"))

        val testSrc = source("apps/child-android/app/src/androidTest/java/com/familyshield/agent/escape/LockEscapeInstrumentedTest.kt")
        assertTrue(testSrc.contains("resetShadeTraceForTest()"))
        assertTrue(testSrc.contains("outcome = \"PASS\""))
        assertTrue(testSrc.contains("outcome = \"FAIL\""))
        assertTrue(testSrc.contains("AL01_E06_TRACE outcome=\$outcome openRequested=\$openRequested"))
        assertTrue("original 8-second E06 assertion stays intact", testSrc.contains("Until.hasObject(By.pkg(pkg).text(lockTitle)), 8_000L"))
    }

    @Test
    fun `AL01 E06 empty-trace synthetic control - distinguishes no service event, unbound service, and events without sleeps or extra opens`() {
        // Mutant M13 (#1902 Codex review 7702494890): collapse blank reset output and unbound sentinel
        // into one state or discard UiDevice.openNotification()'s boolean return -> an empty passing
        // trace becomes indistinguishable from an unbound service or an actual collapse.
        val buffer = ShadePolicy.TraceBuffer()
        assertEquals("reset must start empty for the no-event synthetic control", "", buffer.reset())

        fun classify(rawTrace: String): String = when {
            rawTrace == "service not bound" -> "service_unbound"
            rawTrace.isBlank() -> "no_service_event"
            else -> "events"
        }

        // Synthetic control: service bound, reset called, zero service events observed after openNotification().
        assertEquals("no_service_event", classify(buffer.snapshot()))
        // Distinct state: service unbound sentinel.
        assertEquals("service_unbound", classify("service not bound"))
        // Distinct state: at least one service event observed.
        val nonEmpty = buffer.record(1_000L, "trigger:windowState dismissed=true")
        assertEquals("events", classify(nonEmpty))

        // Verify LockEscapeInstrumentedTest keeps a single openNotification() call, captures its boolean,
        // records monotonic elapsedMs to the existing observation, distinguishes all 3 states, adds no
        // sleeps, and puts no raw window/focus data into AL01_E06_TRACE.
        val testSrc = source("apps/child-android/app/src/androidTest/java/com/familyshield/agent/escape/LockEscapeInstrumentedTest.kt")
        val e06Method = testSrc
            .substringAfter("fun al01_e06_notificationShadeCollapsesAndStaysLocked()")
            .substringBefore("fun al01_e10_powerMenuDoesNotUnlockOrBypassLock()")
        assertEquals("exactly one openNotification() call (no extra opening)", 1, e06Method.split("device.openNotification()").size - 1)
        assertTrue("captures openNotification() boolean result", e06Method.contains("val openRequested = device.openNotification()"))
        assertTrue("records monotonic start timestamp before request", e06Method.contains("val requestStartMs = android.os.SystemClock.elapsedRealtime()"))
        assertTrue("records monotonic elapsedMs after observation", e06Method.contains("val elapsedMs = (android.os.SystemClock.elapsedRealtime() - requestStartMs).coerceAtLeast(0L)"))
        assertTrue(e06Method.indexOf("requestStartMs") < e06Method.indexOf("device.openNotification()"))
        assertTrue(e06Method.indexOf("Until.hasObject(By.pkg(pkg).text(lockTitle)), 8_000L") < e06Method.indexOf("val elapsedMs ="))
        assertFalse("no new sleeps in E06", e06Method.contains("Thread.sleep") || e06Method.contains("SystemClock.sleep"))
        assertTrue(testSrc.contains("TRACE_STATE_UNBOUND = \"service_unbound\""))
        assertTrue(testSrc.contains("TRACE_STATE_NO_EVENT = \"no_service_event\""))
        assertTrue(testSrc.contains("TRACE_STATE_EVENTS = \"events\""))
        val formatter = testSrc.substringAfter("internal fun formatE06DiagnosticLine(")
        assertFalse("formatter carries no raw window dumps", formatter.contains("focusDump") || formatter.contains("visibleWindows") || formatter.contains("shadeDump"))
    }

    @Test
    fun `AL01 E06 workflow - emulator script preserves Gradle exit status across runner line splitting and logcat states`() {
        // Mutant M12 (#1902 Codex review 7701667242): split `script:` across multiple lines in
        // child-android.yml (`script: |`) -> android-emulator-runner runs each line in a fresh shell,
        // so `$rc` is lost before `exit $rc` and a Gradle exit 17 silently turns into exit 0.
        val workflow = source(".github/workflows/child-android.yml")
        val emulatorSection = workflow
            .substringAfter("name: Run child-escape instrumentation tests on API 34 emulator")
            .substringBefore("name: Verify non-zero instrumentation test execution")
        val lines = emulatorSection.lines()
        val scriptIdx = lines.indexOfFirst { it.trimStart().startsWith("script:") }
        assertTrue("emulator step must define script:", scriptIdx >= 0)
        val scriptLine = lines[scriptIdx]
        val baseIndent = scriptLine.indexOf("script:")
        val inlineValue = scriptLine.substringAfter("script:").trim()
        val rawScript = if (inlineValue.isNotEmpty() && inlineValue != "|" && inlineValue != "|-" && inlineValue != ">") {
            inlineValue
        } else {
            lines.drop(scriptIdx + 1)
                .takeWhile { it.isBlank() || it.indexOfFirst { ch -> !ch.isWhitespace() } > baseIndent }
                .joinToString("\n")
        }
        // Replicate reactivecircus/android-emulator-runner script-parser.ts:4-11 + main.ts:215-228:
        // split by newline, trim, drop empty, execute each line in its own fresh `sh -c` process.
        val runnerCommands = rawScript.split(Regex("\\r?\\n")).map { it.trim() }.filter { it.isNotEmpty() }
        assertEquals("workflow script must stay a single runner line so rc stays in one shell", 1, runnerCommands.size)

        val sh = listOf("/bin/sh", "C:\\Program Files\\Git\\bin\\sh.exe", "sh")
            .firstOrNull { candidate -> candidate == "sh" || File(candidate).isFile }
            ?: "sh"
        val tmpDir = java.nio.file.Files.createTempDirectory("e06-workflow-script-test").toFile()
        try {
            val gradlew = File(tmpDir, "gradlew").apply {
                writeText("#!/bin/sh\nexit \"\${FAKE_GRADLE_EXIT:-0}\"\n")
                setExecutable(true)
            }
            File(tmpDir, "adb").apply {
                writeText(
                    "#!/bin/sh\n" +
                        "case \"\${FAKE_ADB_MODE:-present}\" in\n" +
                        "  present) printf 'I/OsraE06Trace( 1): AL01_E06_TRACE outcome=PASS trace=[1000 trigger:windowState dismissed=true]\\n'; exit 0 ;;\n" +
                        "  absent) exit 0 ;;\n" +
                        "  fail) exit 2 ;;\n" +
                        "esac\n",
                )
                setExecutable(true)
            }
            assertTrue(gradlew.isFile)

            fun runAsEmulatorRunner(gradleExit: Int, adbMode: String): Pair<Int, String> {
                val out = StringBuilder()
                for (cmd in runnerCommands) {
                    val pb = ProcessBuilder(sh, "-c", cmd).directory(tmpDir).redirectErrorStream(true)
                    val env = pb.environment()
                    val existingPath = env["PATH"] ?: env["Path"] ?: ""
                    val tmpPosix = tmpDir.absolutePath.replace('\\', '/')
                    env["PATH"] = "$tmpPosix:$existingPath"
                    env["FAKE_GRADLE_EXIT"] = gradleExit.toString()
                    env["FAKE_ADB_MODE"] = adbMode
                    val proc = pb.start()
                    out.append(proc.inputStream.bufferedReader().readText())
                    val code = proc.waitFor()
                    if (code != 0) return code to out.toString()
                }
                return 0 to out.toString()
            }

            for (gradleExit in listOf(0, 17)) {
                for (adbMode in listOf("present", "absent", "fail")) {
                    val (exitCode, stdout) = runAsEmulatorRunner(gradleExit, adbMode)
                    assertEquals(
                        "gradleExit=$gradleExit adbMode=$adbMode must preserve exact exit status; out=$stdout",
                        gradleExit,
                        exitCode,
                    )
                    if (adbMode == "present") {
                        assertTrue(
                            "trace must survive stdout for gradleExit=$gradleExit; out=$stdout",
                            stdout.contains("AL01_E06_TRACE outcome=PASS trace=[1000 trigger:windowState dismissed=true]"),
                        )
                    } else {
                        assertFalse(
                            "no phantom trace when adbMode=$adbMode; out=$stdout",
                            stdout.contains("AL01_E06_TRACE "),
                        )
                    }
                }
            }
        } finally {
            tmpDir.deleteRecursively()
        }

        // Verify the XML summary gate stays intact.
        assertTrue(workflow.contains("if tests < 38 or failures != 0 or errors != 0 or skipped != 0:"))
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
