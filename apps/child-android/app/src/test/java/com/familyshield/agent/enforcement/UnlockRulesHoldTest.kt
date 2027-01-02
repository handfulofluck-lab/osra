package com.familyshield.agent.enforcement

import com.familyshield.agent.commands.CommandOutcome
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.security.EnforceabilityPolicy
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #2610 F (lead 8259396986 / A33 20:19 row; Codex 8261322483 points 1–4; Ahmed 8261335485): an Unlock handled while
 * the rules are not read yet (`rulesReady=false`) keeps the shown Lock page until the rules are read (at most
 * [UnlockRulesHoldPolicy.HOLD_MS]) and then acts **in place** on the page still in front — never by launching a task,
 * never on a paused page or behind the phone's keyguard, one completion for the newest lift only.
 *
 * Mutants, one per row:
 * - closing the page at once when rulesReady=false (hold always false) -> [hold only when the rules are not ready
 *   and the Lock page is showing].
 * - acting on a page that only counts as showing between onPause and onStop, or behind the keyguard ->
 *   [only the page still in front completes, never a paused or keyguard-covered one] and the wiring row.
 * - launching a task to bring the page forward -> wiring row (completeHeldUnlock / refreshHeldPage contain no
 *   startActivity, no EXTRA_MODE, no keyguard dismissal).
 * - two held Unlocks both completing, or an older one after a newer Lock -> wiring row (one token, bump on unlock,
 *   lock and clear).
 * - dismissing a page after a newer Lock was stored while it was held -> [a page is left alone when a newer Lock
 *   was stored while it was held].
 * - the log saying `false` for both "rules unread" and "rules read, no bedtime" -> [the log word separates unread
 *   rules from a failed evaluation and from no bedtime].
 * - the ack claiming the page is already dismissed -> [the acknowledgement does not claim the page is gone].
 * - an unbounded hold -> [the hold is bounded].
 * - moving the bedtime suppression after the hold (late rules suppressing a bedtime) -> wiring row.
 */
class UnlockRulesHoldTest {

    @Test
    fun `hold only when the rules are not ready and the Lock page is showing`() {
        assertTrue("rules unread and the Lock page is up: held", UnlockRulesHoldPolicy.hold(rulesReady = false, lockPageShowing = true))
        assertFalse("rules ready: the unlock decides and closes as before", UnlockRulesHoldPolicy.hold(rulesReady = true, lockPageShowing = true))
        assertFalse("no page to hold", UnlockRulesHoldPolicy.hold(rulesReady = false, lockPageShowing = false))
        assertFalse(UnlockRulesHoldPolicy.hold(rulesReady = true, lockPageShowing = false))
    }

    @Test
    fun `only the page still in front completes, never a paused or keyguard-covered one`() {
        assertTrue("resumed page, no keyguard: completes in place", UnlockRulesHoldPolicy.mayCompleteInPlace(pageResumed = true, keyguardLocked = false))
        assertFalse("paused but not yet stopped (still counted as showing): left alone", UnlockRulesHoldPolicy.mayCompleteInPlace(pageResumed = false, keyguardLocked = false))
        assertFalse("stopped behind the phone's own lock screen: left alone", UnlockRulesHoldPolicy.mayCompleteInPlace(pageResumed = false, keyguardLocked = true))
        assertFalse("keyguard in front: no dismissal and no change", UnlockRulesHoldPolicy.mayCompleteInPlace(pageResumed = true, keyguardLocked = true))
    }

    @Test
    fun `a page is left alone when a newer Lock was stored while it was held`() {
        assertTrue(UnlockRulesHoldPolicy.pageStays(manualLockStoredAgain = true))
        assertFalse(UnlockRulesHoldPolicy.pageStays(manualLockStoredAgain = false))
    }

    @Test
    fun `the log word separates unread rules from a failed evaluation and from no bedtime`() {
        assertEquals("timeout: the rules were never read", "unread", UnlockRulesHoldPolicy.modeWord(rulesRead = false, ruleMode = null, evaluationFailed = false))
        assertEquals("rules read, the mode evaluation threw", "error", UnlockRulesHoldPolicy.modeWord(rulesRead = true, ruleMode = null, evaluationFailed = true))
        assertEquals("no rule mode value at all", "error", UnlockRulesHoldPolicy.modeWord(rulesRead = true, ruleMode = null, evaluationFailed = false))
        assertEquals("rules read, no bedtime holds", LockState.MODE_NONE, UnlockRulesHoldPolicy.modeWord(rulesRead = true, ruleMode = LockState.MODE_NONE, evaluationFailed = false))
        assertEquals("rules read, bedtime holds", LockActivity.MODE_BEDTIME, UnlockRulesHoldPolicy.modeWord(rulesRead = true, ruleMode = LockActivity.MODE_BEDTIME, evaluationFailed = false))
    }

    @Test
    fun `the acknowledgement does not claim the page is gone`() {
        val detail = (EnforceabilityPolicy.unlockHeldOutcome() as CommandOutcome.Applied).detail
        assertEquals(mapOf("screen" to "held"), detail)
        assertFalse("not dismissed while the page is still held", detail["screen"] == "dismissed")
        assertEquals("the ordinary unlock ack is unchanged", mapOf("screen" to "dismissed"), (EnforceabilityPolicy.unlockOutcome(lockScreenShowing = true) as CommandOutcome.Applied).detail)
    }

    @Test
    fun `the hold is bounded`() {
        assertEquals(2_000L, UnlockRulesHoldPolicy.HOLD_MS)
        assertTrue("within the visible lifted Lock bound the lead accepted (up to 3 s)", UnlockRulesHoldPolicy.HOLD_MS <= 3_000L)
    }

    @Test
    fun `the wait ends at its running-clock bound or its own completion`() {
        UnlockRulesHoldPolicy.begin(token = 7L, startedAtMs = 1_000L)
        UnlockRulesHoldPolicy.begin(token = 8L, startedAtMs = 2_000L)
        UnlockRulesHoldPolicy.complete(7L)
        assertTrue("the second wait is active and a stale completion cannot clear it", UnlockRulesHoldPolicy.isWaiting(2_001L))
        UnlockRulesHoldPolicy.complete(8L)
        assertFalse("the completion alone clears its own wait", UnlockRulesHoldPolicy.isWaiting(2_001L))

        UnlockRulesHoldPolicy.begin(token = 9L, startedAtMs = 4_000L)
        assertTrue("lifted before the rules: the page is held", UnlockRulesHoldPolicy.isWaiting(5_999L))
        assertFalse("no answer by the bound: the page may close", UnlockRulesHoldPolicy.isWaiting(6_000L))
        UnlockRulesHoldPolicy.cancel()
    }

    @Test
    fun `a newer Lock or an ordinary lift cancels the wait immediately`() {
        UnlockRulesHoldPolicy.begin(token = 9L, startedAtMs = 1_000L)
        UnlockRulesHoldPolicy.cancel()
        assertFalse("a newer Lock wins without waiting for the worker", UnlockRulesHoldPolicy.isWaiting(1_001L))
    }

    @Test
    fun `wiring — pre-push corrections in CommandDispatcher, LockActivity and the policy`() {
        val root = listOf(File("src/main/java"), File("app/src/main/java")).first(File::exists)
        val dispatcher = root.resolve("com/familyshield/agent/commands/CommandDispatcher.kt").readText()
        val unlock = dispatcher.substringAfter("private fun unlock(issuedAtIso: String? = null)").substringBefore("private fun holdLockPageUntilRulesRead")
        val unlockDecision = unlock.indexOf("bedtimeWindowToSuppressOnUnlock(")
        val holdCall = unlock.indexOf("if (UnlockRulesHoldPolicy.hold(rulesReady, LockActivity.isShowing)) return holdLockPageUntilRulesRead()")
        assertTrue("the unlock holds the page when the rules are not ready", holdCall >= 0)
        assertTrue("the bedtime suppression is decided BEFORE the hold, from the rules cached at the unlock (no late suppression)",
            unlockDecision in 0 until holdCall)

        val held = dispatcher.substringAfter("private fun holdLockPageUntilRulesRead()").substringBefore("private fun completeHeldUnlock")
        assertTrue("one token per accepted lift, taken first", held.contains("val token = unlockHoldSeq.incrementAndGet()"))
        assertTrue("the lock is lifted in state at once", held.contains("releaseManualLockState()"))
        assertTrue("the process-wide wait starts with the Unlock token", held.contains("UnlockRulesHoldPolicy.begin(token, startedAtMs)"))
        assertTrue("the wait begins before the manual Lock state is released",
            held.indexOf("UnlockRulesHoldPolicy.begin(token, startedAtMs)") in 0 until held.indexOf("releaseManualLockState()"))
        assertTrue("the clock starts at the Unlock, before the worker starts", held.indexOf("val startedAtMs =") in 0 until held.indexOf("scope.launch"))
        assertTrue("it waits for the rules to be cached, bounded by HOLD_MS", held.contains("rules.cachedRules() != null") && held.contains("UnlockRulesHoldPolicy.HOLD_MS"))
        assertTrue("a failed evaluation is told apart from a timeout", held.contains("evaluationFailed = mode.isFailure"))
        assertTrue("the worker wait is measured from the Unlock (not the visible page time)", held.contains("val waitMs = android.os.SystemClock.elapsedRealtime() - startedAtMs"))
        assertTrue("the completion is posted on the main thread with the token",
            held.contains("mainHandler.post { completeHeldUnlock(token, rulesRead, modeWord, waitMs) }"))
        assertTrue("the ack says held, not dismissed", held.contains("return EnforceabilityPolicy.unlockHeldOutcome()"))
        assertFalse("the held unlock does not call clearManualOverlay first", unlock.substringBefore("holdLockPageUntilRulesRead()").contains("return clearManualOverlay()"))

        val complete = dispatcher.substringAfter("private fun completeHeldUnlock(token: Long, rulesRead: Boolean, modeWord: String, waitMs: Long)").substringBefore("/** #1445")
        assertTrue("the completion clears only its own wait", complete.contains("UnlockRulesHoldPolicy.complete(token)"))
        assertTrue("a stale completion (newer Unlock, newer Lock, another lift) does nothing", complete.contains("if (unlockHoldSeq.get() != token) return"))
        assertTrue("a newer stored Lock keeps the page", complete.contains("UnlockRulesHoldPolicy.pageStays(com.familyshield.agent.enforcement.LockState.mode(context) == LockActivity.MODE_LOCKED)"))
        assertTrue("it acts in place through the running page", complete.contains("LockActivity.refreshHeldPage()"))
        assertTrue("the log names the rules read, the mode and the worker wait", complete.contains("unlock hold rulesRead=\$rulesRead ruleMode=\$modeWord waitMs=\$waitMs"))
        for (forbidden in listOf("startActivity", "EXTRA_MODE", "dismissLockPage", "MODE_UNLOCK", "requestDismissKeyguard", "Intent(")) {
            assertFalse("completeHeldUnlock launches nothing and requests no keyguard dismissal: no $forbidden", complete.contains(forbidden))
        }
        val lockBody = dispatcher.substringAfter("private fun lock(issuedAtIso: String? = null)").substringBefore("private fun unlock(issuedAtIso: String? = null)")
        assertTrue("a newer Lock command invalidates an older held completion", lockBody.contains("unlockHoldSeq.incrementAndGet()"))
        assertTrue("a newer Lock cancels the wait at once", lockBody.contains("UnlockRulesHoldPolicy.cancel()"))
        val clearBody = dispatcher.substringAfter("private fun clearManualOverlay()").substringBefore("private fun releaseManualLockState()")
        assertTrue("any lift that clears the state supersedes a held completion", clearBody.contains("unlockHoldSeq.incrementAndGet()"))
        assertTrue("an ordinary lift cancels the wait at once", clearBody.contains("UnlockRulesHoldPolicy.cancel()"))
        assertTrue("the ordinary unlock path is unchanged: state released, page dismissed",
            clearBody.contains("releaseManualLockState()") && clearBody.contains("dismissLockPage()"))

        val activity = root.resolve("com/familyshield/agent/commands/LockActivity.kt").readText()
        assertTrue("the running instance is tracked", activity.contains("private var activeInstance: LockActivity? = null") && activity.contains("activeInstance = this"))
        assertTrue("only the resumed page completes, never while the phone's keyguard is locked",
            activity.contains("self.lifecycle.currentState == androidx.lifecycle.Lifecycle.State.RESUMED") &&
                activity.contains("isKeyguardLocked == true") &&
                activity.contains("UnlockRulesHoldPolicy.mayCompleteInPlace("))
        val refreshBody = activity.substringAfter("internal fun refreshHeldPage(): Boolean {").substringBefore("@Composable")
        assertTrue("it re-reads the effective mode on the same page", refreshBody.contains("val mode = self.currentEffectiveMode()"))
        assertTrue("nothing holding finishes the page; a new mode redraws it in place", refreshBody.contains("self.finish()") && refreshBody.contains("if (mode != self.shownMode) self.applyMode(self.intent)"))
        for (forbidden in listOf("startActivity", "EXTRA_MODE", "requestDismissKeyguard", "Intent(")) {
            assertFalse("refreshHeldPage launches nothing: no $forbidden", refreshBody.contains(forbidden))
        }
        assertTrue("onResume leaves a pending Unlock for its completion alone",
            activity.substringAfter("override fun onResume()").substringBefore("override fun onUserLeaveHint").contains("if (UnlockRulesHoldPolicy.isWaiting()) return"))
        assertTrue("onResume keeps its own check for a page that comes back (bedtime redraws, nothing holding finishes)",
            activity.substringAfter("override fun onResume()").substringBefore("override fun onUserLeaveHint()").let {
                it.contains("LockScreenPolicy.resolve(currentEffectiveMode(), intent.getStringExtra(EXTRA_MODE))") &&
                    it.contains("if (decision !is LockScreenPolicy.Decision.Show) finish()") &&
                    it.contains("if (decision.mode != shownMode) applyMode(intent)")
            })
        val service = root.resolve("com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()
        assertTrue("a late lifted answer cannot close the page while rules are still pending",
            service.substringAfter("private fun dismissLateLiftedLock()").substringBefore("private fun onUserPresentLockCheck()")
                .contains("if (UnlockRulesHoldPolicy.isWaiting()) return"))
        val policy = root.resolve("com/familyshield/agent/security/EnforceabilityPolicy.kt").readText()
        assertTrue("a held unlock has its own word", policy.contains("HELD(\"held\")") && policy.contains("fun unlockHeldOutcome()"))
        val manifest = listOf(File("src/main/AndroidManifest.xml"), File("app/src/main/AndroidManifest.xml")).first(File::exists).readText()
        val lockDecl = manifest.substringAfter("<activity android:name=\".commands.LockActivity\"").substringBefore("</activity>")
        assertTrue("LockActivity is singleTask as every other raise assumes", lockDecl.contains("android:launchMode=\"singleTask\""))
    }
}
