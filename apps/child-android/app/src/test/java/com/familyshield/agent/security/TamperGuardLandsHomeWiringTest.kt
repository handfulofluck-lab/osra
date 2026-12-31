package com.familyshield.agent.security

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #484 (Flip4, 1 Nov): after the tamper gate fired, the screen left behind varied across runs — the admin
 * list, Home, or the gate still holding — because the service sent an asynchronous GLOBAL_ACTION_BACK just
 * before opening the gate, and it landed on either window. One end state now: the gate always opens over the
 * guarded screen, and every way out of it without the PIN goes Home. One exception: a gate the ring screen opened
 * closes onto the ring screen while the ring runs.
 *
 * Source-text rows, the `UnlinkedOverlayWiringTest` shape: this is the ordering of two framework calls inside
 * an accessibility service and an activity a plain JVM test cannot start. The phone row on #484 proves the end
 * state on the Flip4.
 *
 * Mutants: put `performGlobalAction(GLOBAL_ACTION_BACK)` back in the guard → [the guard opens the gate without
 * sending BACK first]; make "Go back", hardware back or the fifth wrong PIN `finish()` instead of `goHome()` →
 * [every way out without the PIN goes Home]; drop the HOME intent from `goHome` → [goHome lands on Home];
 * never clear `GuardGateState.showing`, or go back to a bare time check → [the debounce asks the policy];
 * drop the ring exception, put it after the HOME intent, or let the guard's gate use it → [a gate the ring screen
 * opened closes onto the ring screen];
 * drop `resizeableActivity="false"` from the gate → [the gate never shares the screen].
 */
class TamperGuardLandsHomeWiringTest {

    private val service = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
    private val gate = sourceFile("app/src/main/java/com/familyshield/agent/security/TamperGuardActivity.kt")
    private val manifest = sourceFile("app/src/main/AndroidManifest.xml")

    @Test
    fun `the guard opens the gate without sending BACK first`() {
        // osra-security#7: the launch moved into stepIn, which the guard and the cover share.
        val guard = service.substringAfter("private fun guardProtectionScreens(", missingDelimiterValue = "")
            .substringBefore("private fun coverSharedProtectionScreens(", missingDelimiterValue = "")
        assertTrue("the guard steps in", guard.contains("stepIn(screen, pkg, now)"))
        assertTrue("guardProtectionScreens is where it was", guard.contains("TamperGuardTaskActivity::class.java"))
        assertFalse("no BACK before the gate", guard.contains("GLOBAL_ACTION_BACK"))
        assertFalse("and no HOME, which would defer the gate's launch (#460)", guard.contains("GLOBAL_ACTION_HOME"))
    }

    @Test
    fun `every way out without the PIN goes Home`() {
        val back = gate.substringAfter("back.setOnClickListener", missingDelimiterValue = "").substringBefore("\n", missingDelimiterValue = "")
        assertTrue("Go back", back.contains("goHome()"))
        val hardware = gate.substringAfter("override fun handleOnBackPressed()", missingDelimiterValue = "").substringBefore("}", missingDelimiterValue = "")
        assertTrue("hardware back", hardware.contains("goHome()"))
        assertTrue("the fifth wrong PIN", gate.contains("if (attempts >= MAX_ATTEMPTS) goHome()"))
        // The only finish() outside goHome is the verified-PIN path.
        val outsideGoHome = gate.substringBefore("private fun goHome()")
        assertEquals("one finish() before goHome, after a verified PIN", 1, Regex("""\bfinish\(\)""").findAll(outsideGoHome).count())
        val verified = gate.substringAfter("if (pinStore.verify(entered)) {").substringBefore("} else {")
        assertTrue(verified.contains("finish()"))
    }

    /**
     * Android 16 doesn't call `onBackPressed()` for an app that targets API 36. Mutants: move the gate's Back into
     * an `onBackPressed` override, or drop the ring screen's callback → this test.
     */
    @Test
    fun `Back works without onBackPressed`() {
        assertFalse("the PIN gate", gate.contains("override fun onBackPressed()"))
        assertTrue("the PIN gate", gate.contains("onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true)"))
        val ring = sourceFile("app/src/main/java/com/familyshield/agent/commands/RingActivity.kt")
        assertTrue("the ring screen", ring.contains("onBackInvokedDispatcher.registerOnBackInvokedCallback("))
    }

    /** Mutant: drop the property → Android 16 may put these screens in split screen on a tablet or open fold. */
    @Test
    fun `wide screens keep the no-split rule on Android 16`() {
        val entry = manifest.substringAfter("android.window.PROPERTY_COMPAT_ALLOW_RESTRICTED_RESIZABILITY", missingDelimiterValue = "")
            .substringBefore("/>", missingDelimiterValue = "")
        assertTrue(entry.contains("android:value=\"true\""))
    }

    @Test
    fun `goHome lands on Home`() {
        val goHome = gate.substringAfter("private fun goHome()", missingDelimiterValue = "").substringBefore("\n    }", missingDelimiterValue = "")
        assertTrue(goHome.contains("Intent.ACTION_MAIN"))
        assertTrue(goHome.contains("Intent.CATEGORY_HOME"))
        assertTrue(goHome.contains("finish()"))
    }

    @Test
    fun `a gate the ring screen opened closes onto the ring screen`() {
        val goHome = gate.substringAfter("private fun goHome()", missingDelimiterValue = "").substringBefore("\n    }", missingDelimiterValue = "")
        val exception = goHome.indexOf("if (returnsToRing()) {")
        assertTrue("decided before the HOME intent", exception in 0 until goHome.indexOf("Intent.ACTION_MAIN"))
        val branch = goHome.substring(exception).substringBefore("\n        }")
        assertTrue("it closes and stops there", branch.contains("finish()") && branch.contains("return"))
        val rule = gate.substringAfter("private fun returnsToRing(): Boolean =", missingDelimiterValue = "").substringBefore("\n\n")
        assertTrue("never the guard's gate", rule.contains("!guardGate &&"))
        assertTrue("only the ring screen's own gate", rule.contains("callingActivity?.className == com.familyshield.agent.commands.RingActivity::class.java.name"))
        assertTrue("only while the ring runs", rule.contains("com.familyshield.agent.commands.Ringer.isRinging"))
    }

    @Test
    fun `the debounce asks the policy, fed by the gate's own lifecycle`() {
        val guard = service.substringAfter("private fun guardProtectionScreens(", missingDelimiterValue = "")
            .substringBefore("\n    private ", missingDelimiterValue = "")
        assertTrue(
            "the service calls the pure rule with both flags",
            guard.contains("now, lastGuardMs, GuardGateState.showing, GuardGateState.resumedSince(lastGuardMs),"),
        )
        assertTrue(
            "osra-security#7: and with the multi-window flag and the window identity",
            guard.contains("gateMultiWindow = GuardGateState.multiWindow, newWindow = newWindow,") &&
                guard.contains("event.windowId != guardedWindowId") &&
                guard.contains("guardedWindowId = event.windowId"),
        )
        assertFalse("and no bare time check", guard.contains("now - lastGuardMs <"))
        val onResume = gate.substringAfter("override fun onResume()", missingDelimiterValue = "").substringBefore("\n    }", missingDelimiterValue = "")
        assertTrue("showing set on resume", onResume.contains("GuardGateState.showing = true"))
        assertTrue("and the resume time recorded", onResume.contains("GuardGateState.lastResumedMs = System.currentTimeMillis()"))
        val onPause = gate.substringAfter("override fun onPause()", missingDelimiterValue = "").substringBefore("\n    }", missingDelimiterValue = "")
        assertTrue("showing cleared on pause", onPause.contains("GuardGateState.showing = false"))
    }

    @Test
    fun `the gate never shares the screen, so it always pauses when it leaves the front`() {
        val entry = manifest.substringAfter("android:name=\".security.TamperGuardActivity\"", missingDelimiterValue = "")
            .substringBefore("/>", missingDelimiterValue = "")
        assertTrue("the gate's manifest entry is where it was", entry.contains("android:exported=\"false\""))
        assertTrue("not resizeable: no split screen, where both halves stay resumed", entry.contains("android:resizeableActivity=\"false\""))
    }

    // osra-security#7. Mutants: launch TamperGuardActivity from the guard again, or drop the task entry's
    // taskAffinity / resizeableActivity → [the guard's gate is alone in a task that cannot be split]; drop the
    // multi-window handling from the gate, restore a relaunch, or mark the base as the guard's gate → [a gate
    // sharing the screen refuses it].

    @Test
    fun `the guard's gate is alone in a task that cannot be split`() {
        val entry = manifest.substringAfter("android:name=\".security.TamperGuardTaskActivity\"", missingDelimiterValue = "")
            .substringBefore("/>", missingDelimiterValue = "")
        assertTrue("the task gate is declared", entry.contains("android:exported=\"false\""))
        assertTrue("its own task, not OSRA's (whose root is resizeable)", entry.contains("android:taskAffinity=\"\""))
        assertTrue("not resizeable", entry.contains("android:resizeableActivity=\"false\""))
        assertTrue("one per device", entry.contains("android:launchMode=\"singleTask\""))
        assertTrue("same screen", gate.contains("class TamperGuardTaskActivity : TamperGuardActivity()"))
        val guard = service.substringAfter("private fun guardProtectionScreens(", missingDelimiterValue = "")
            .substringBefore("\n    private ", missingDelimiterValue = "")
        assertFalse("the guard never opens the in-task gate", guard.contains("Intent(this, TamperGuardActivity::class.java)"))
        // Review of #546: a toggle can enter split screen as easily as leave it.
        assertFalse("no split-screen toggle", service.contains("GLOBAL_ACTION_TOGGLE_SPLIT_SCREEN"))
    }

    @Test
    fun `a gate sharing the screen refuses it`() {
        val onResume = gate.substringAfter("override fun onResume()", missingDelimiterValue = "").substringBefore("\n    }", missingDelimiterValue = "")
        assertTrue("checked on resume", onResume.contains("onSharingChanged(isInMultiWindowMode)"))
        val changed = gate.substringAfter("override fun onMultiWindowModeChanged(", missingDelimiterValue = "").substringBefore("\n    }", missingDelimiterValue = "")
        assertTrue("and on every change", changed.contains("onSharingChanged(isInMultiWindowMode)"))
        val sharing = gate.substringAfter("private fun onSharingChanged(", missingDelimiterValue = "").substringBefore("\n    }", missingDelimiterValue = "")
        assertTrue("the flag the guard reads, for any gate", sharing.contains("GuardGateState.multiWindow = inMultiWindow"))
        assertTrue("Home only for the guard's gate", sharing.contains("if (GuardMultiWindowPolicy.goHome(guardGate, inMultiWindow)) goHome()"))
        assertFalse("never starts itself again (a singleTask root would close)", sharing.contains("startActivity("))
        assertFalse("an in-app gate keeps its result (#546 point 3)", sharing.contains("finish()") || sharing.contains("setResult("))
        assertTrue("the base is an in-app gate", gate.contains("protected open val guardGate: Boolean = false"))
        assertTrue("the task gate is the guard's", gate.substringAfter("class TamperGuardTaskActivity").contains("override val guardGate: Boolean = true"))
        val onPause = gate.substringAfter("override fun onPause()", missingDelimiterValue = "").substringBefore("\n    }", missingDelimiterValue = "")
        assertTrue("cleared on pause", onPause.contains("GuardGateState.multiWindow = false"))
    }

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }

    /**
     * Claude's blocking item on #792: the activity's wiring had no row, so both mutants he named would survive —
     * putting the count back in a field, and checking `isLocked` *after* `verify`. Nothing read the click handler.
     *
     * Mutant: move the `isLocked` check below `pinStore.verify(` → [the lockout is checked before the PIN] goes red.
     * Mutant: read the count from a field instead of `attemptStore` → [the count lives in the store, not in a field].
     */
    @Test
    fun `the lockout is checked before the PIN`() {
        val handler = gate.substringAfter("unlock.setOnClickListener", missingDelimiterValue = "")
        val lockCheck = handler.indexOf("PinLockout.isLocked(")
        val verify = handler.indexOf("pinStore.verify(")
        assertTrue("the handler checks the lockout", lockCheck >= 0)
        assertTrue("and verifies the PIN", verify >= 0)
        assertTrue("the lockout is decided before any PIN is tried", lockCheck < verify)
        val refusal = handler.substringAfter("if (PinLockout.isLocked(state, elapsed)) {", missingDelimiterValue = "")
            .substringBefore("}", missingDelimiterValue = "")
        assertTrue("a closed gate leaves the handler", refusal.contains("return@setOnClickListener"))
    }

    /** The count is in the store, not in a field of the activity: a field is what the mutant would add back. */
    @Test
    fun `the count lives in the store, not in a field`() {
        val failure = gate.substringAfter("} else {", missingDelimiterValue = "")
        assertTrue("a failed attempt is written", failure.contains("attemptStore.write("))
        assertTrue("from the state it read", failure.contains("PinLockout.recordFailure(state,"))
        val lockedState = gate.substringAfter("private fun lockedState()", missingDelimiterValue = "")
            .substringBefore("private fun noticeText(", missingDelimiterValue = "")
        assertTrue("the count is read from the attempt store", lockedState.contains("attemptStore.read()"))
        assertFalse(
            "no attempt counter field",
            Regex("""private var \w*(attempt|fail)\w*""", RegexOption.IGNORE_CASE).containsMatchIn(gate),
        )
    }
}
