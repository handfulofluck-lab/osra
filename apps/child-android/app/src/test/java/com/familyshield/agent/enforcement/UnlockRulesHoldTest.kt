package com.familyshield.agent.enforcement

import com.familyshield.agent.commands.LockActivity
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #2610 F (lead 8259396986 / A33 20:19 row): an Unlock handled while the rules are not read yet (`rulesReady=false`)
 * keeps the shown Lock page until the rules are read (at most [UnlockRulesHoldPolicy.HOLD_MS]) instead of closing
 * it first — the screen behind it (OSRA's own "My day") must not show for a moment before bedtime.
 *
 * Mutants, one per row:
 * - closing the page at once when rulesReady=false (hold always false) -> [hold only when the rules are not ready
 *   and the Lock page is showing].
 * - dismissing the held page when the rules arrive instead of letting bedtime take it over (today's gap) ->
 *   [once the rules are read, the rule mode takes the page over in place].
 * - dismissing a page after a newer Lock was stored while it was held -> [a page is left alone when a newer Lock
 *   was stored while it was held].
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
    fun `once the rules are read, the rule mode takes the page over in place`() {
        assertEquals(
            UnlockRulesHoldPolicy.Outcome.RULE_MODE_TAKES_PAGE,
            UnlockRulesHoldPolicy.outcome(LockActivity.MODE_BEDTIME),
        )
        assertEquals(
            UnlockRulesHoldPolicy.Outcome.DISMISS,
            UnlockRulesHoldPolicy.outcome(LockState.MODE_NONE),
        )
        assertEquals("no rule mode read in time: dismissed, as an unlock dismisses it today", UnlockRulesHoldPolicy.Outcome.DISMISS, UnlockRulesHoldPolicy.outcome(null))
    }

    @Test
    fun `a page is left alone when a newer Lock was stored while it was held`() {
        assertTrue(UnlockRulesHoldPolicy.pageStays(manualLockStoredAgain = true))
        assertFalse(UnlockRulesHoldPolicy.pageStays(manualLockStoredAgain = false))
    }

    @Test
    fun `the hold is bounded`() {
        assertEquals(2_000L, UnlockRulesHoldPolicy.HOLD_MS)
        assertTrue("within the visible lifted Lock bound the lead accepted (up to 3 s)", UnlockRulesHoldPolicy.HOLD_MS <= 3_000L)
    }

    @Test
    fun `wiring of the hold in CommandDispatcher and LockActivity`() {
        val root = listOf(File("src/main/java"), File("app/src/main/java")).first(File::exists)
        val dispatcher = root.resolve("com/familyshield/agent/commands/CommandDispatcher.kt").readText()
        val unlock = dispatcher.substringAfter("private fun unlock(issuedAtIso: String? = null)").substringBefore("private fun holdLockPageUntilRulesRead")
        val unlockDecision = unlock.indexOf("bedtimeWindowToSuppressOnUnlock(")
        val holdCall = unlock.indexOf("if (UnlockRulesHoldPolicy.hold(rulesReady, LockActivity.isShowing)) return holdLockPageUntilRulesRead()")
        assertTrue("the unlock holds the page when the rules are not ready", holdCall >= 0)
        assertTrue("the bedtime suppression is decided BEFORE the hold, from the rules cached at the unlock (no late suppression)",
            unlockDecision in 0 until holdCall)
        assertFalse("the held unlock does not call clearManualOverlay first", unlock.substringBefore("holdLockPageUntilRulesRead()").contains("return clearManualOverlay()"))
        val held = dispatcher.substringAfter("private fun holdLockPageUntilRulesRead()").substringBefore("private fun finishHeldUnlockPage")
        assertTrue("the lock is lifted in state at once", held.contains("releaseManualLockState()"))
        assertFalse("the page is NOT closed first", held.contains("dismissLockPage()") || held.contains("MODE_UNLOCK"))
        assertTrue("it waits for the rules to be cached", held.contains("rules.cachedRules() != null"))
        assertTrue("bounded by the policy", held.contains("UnlockRulesHoldPolicy.HOLD_MS"))
        assertTrue("and finishes on the main thread", held.contains("mainHandler.post { finishHeldUnlockPage(ruleMode) }"))
        val finish = dispatcher.substringAfter("private fun finishHeldUnlockPage(ruleMode: String?)").substringBefore("private fun resume(")
        assertTrue("a newer stored Lock keeps the page", finish.contains("UnlockRulesHoldPolicy.pageStays(com.familyshield.agent.enforcement.LockState.mode(context) == LockActivity.MODE_LOCKED)"))
        assertTrue("the rule mode takes the page over through a new intent with EXTRA_MODE", finish.contains("UnlockRulesHoldPolicy.Outcome.RULE_MODE_TAKES_PAGE") && finish.contains("putExtra(LockActivity.EXTRA_MODE, ruleMode)"))
        assertTrue("otherwise it dismisses the page", finish.contains("UnlockRulesHoldPolicy.Outcome.DISMISS") && finish.contains("dismissLockPage()"))
        val clear = dispatcher.substringAfter("private fun clearManualOverlay()").substringBefore("private fun releaseManualLockState()")
        assertTrue("the ordinary unlock path is unchanged: state released, page dismissed",
            clear.contains("releaseManualLockState()") && clear.contains("dismissLockPage()"))
        // The in-place takeover rests on LockActivity being singleTask: the new intent redraws the page it shows.
        val activity = root.resolve("com/familyshield/agent/commands/LockActivity.kt").readText()
        assertTrue("LockActivity redraws on a new intent", activity.contains("override fun onNewIntent(intent: Intent)") && activity.contains("applyMode(intent)"))
        val policy = root.resolve("com/familyshield/agent/enforcement/LockScreenPolicy.kt").readText()
        assertTrue("a stored locking mode (bedtime now holds) is what the redraw shows", policy.contains("if (stored != null) return Decision.Show(stored)"))
        val manifest = listOf(File("src/main/AndroidManifest.xml"), File("app/src/main/AndroidManifest.xml")).first(File::exists).readText()
        val lockDecl = manifest.substringAfter("<activity android:name=\".commands.LockActivity\"").substringBefore("</activity>")
        assertTrue("LockActivity is singleTask, so the rule mode replaces the page in place", lockDecl.contains("android:launchMode=\"singleTask\""))
    }
}
