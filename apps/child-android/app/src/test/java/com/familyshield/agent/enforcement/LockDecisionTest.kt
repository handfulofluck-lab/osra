package com.familyshield.agent.enforcement

import android.app.Application
import android.content.Context
import com.familyshield.agent.commands.LockActivity
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * #287 (osra-security#287) Android part (b): the parent's current Lock decision on the phone, from the poll answer's
 * `X-Lock-Decision` header (server part (a), draft #2615). Design 8249285286, lead 8249331435, Ahmed 8247687361.
 *
 * Mutants, one per row:
 * - an older or equal revision applied -> [an older or equal revision changes nothing].
 * - `locked` raising a lock on its own -> [a newer locked only moves the revision].
 * - an answer older than the stored Lock lifting it -> [older unlock than the Lock's server time].
 * - a Lock with no server time opened by an old answer -> [a Lock stored before the update has no server time].
 * - the revision moving backwards / a new pairing inheriting the old one -> [revision never moves backwards],
 *   [a new pairing starts with no decision].
 * - a missing/malformed header changing anything -> [missing or malformed answer].
 * - a local end forgotten across a reboot (its watermark) -> [a local end stays effective].
 * - a newer unlock not lifting the manual Lock -> [lifted after 25 hours offline], [reconnect during bedtime].
 * - the lift suppressing bedtime or doing nothing after it -> wiring row ([the lift goes through the #2610 path]).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class LockDecisionTest {

    private val context: Context get() = RuntimeEnvironment.getApplication()

    private fun header(state: String, revision: Long) =
        """{"state":"$state","revision":$revision,"decidedAt":"2026-12-31T07:40:00.000Z"}"""

    private fun unlocked(revision: Long) = ParentLockDecision(ParentLockDecision.STATE_UNLOCKED, revision)
    private fun locked(revision: Long) = ParentLockDecision(ParentLockDecision.STATE_LOCKED, revision)

    @Test
    fun `parse reads the wire header and treats anything else as unknown`() {
        assertEquals(unlocked(1767163200123L), LockDecisionPolicy.parse(header("unlocked", 1767163200123L)))
        assertEquals(locked(1L), LockDecisionPolicy.parse(header("locked", 1L)))
        assertEquals(locked(42L), LockDecisionPolicy.parse("""{"revision":42, "state":"locked","decidedAt":"x"}"""))
        for (bad in listOf(
            null, "", "  ", "not json", "[]", "{}",
            """{"state":"open","revision":5}""",
            """{"state":"locked"}""",
            """{"state":"locked","revision":0}""",
            """{"state":"locked","revision":-3}""",
            """{"state":"locked","revision":"5"}""",
            """{"revision":5}""",
            """{"state":"locked","revision":5""",
        )) assertNull("must be unknown: $bad", LockDecisionPolicy.parse(bad))
    }

    @Test
    fun `an older or equal revision changes nothing`() {
        val lockTime = 2_000L
        assertEquals(LockDecisionAction.IGNORE, LockDecisionPolicy.decide(5_000, unlocked(4_999), LockActivity.MODE_LOCKED, lockTime))
        assertEquals(LockDecisionAction.IGNORE, LockDecisionPolicy.decide(5_000, unlocked(5_000), LockActivity.MODE_LOCKED, lockTime))
        assertEquals(LockDecisionAction.IGNORE, LockDecisionPolicy.decide(5_000, locked(5_000), LockActivity.MODE_NONE, null))
    }

    @Test
    fun `a newer locked only moves the revision - it never locks on its own`() {
        assertEquals(
            "never locks on its own: no manual Lock stored",
            LockDecisionAction.RECORD_ONLY,
            LockDecisionPolicy.decide(storedRevision = 0, decision = locked(1_000), lockMode = LockState.MODE_NONE, lockIssuedAtMs = null),
        )
        assertEquals(
            "and it does not raise anything over bedtime either",
            LockDecisionAction.RECORD_ONLY,
            LockDecisionPolicy.decide(storedRevision = 0, decision = locked(1_000), lockMode = LockActivity.MODE_BEDTIME, lockIssuedAtMs = null),
        )
    }

    @Test
    fun `lifted after 25 hours offline - the first answer opens the phone`() {
        val lockTime = 10_000L
        val twentyFiveHours = 25L * 60 * 60 * 1000
        assertEquals(
            LockDecisionAction.LIFT_MANUAL_LOCK,
            LockDecisionPolicy.decide(storedRevision = 0, decision = unlocked(lockTime + twentyFiveHours), lockMode = LockActivity.MODE_LOCKED, lockIssuedAtMs = lockTime),
        )
        // A stored Lock represented only by its own time: equal is not newer, one ms later opens.
        assertEquals(LockDecisionAction.RECORD_ONLY, LockDecisionPolicy.decide(0, unlocked(lockTime), LockActivity.MODE_LOCKED, lockTime))
        assertEquals(LockDecisionAction.LIFT_MANUAL_LOCK, LockDecisionPolicy.decide(0, unlocked(lockTime + 1), LockActivity.MODE_LOCKED, lockTime))
    }

    @Test
    fun `older unlock than the Lock's server time does not open the phone`() {
        assertEquals(
            "an old answer (revision before the Lock's own server time) never opens it",
            LockDecisionAction.RECORD_ONLY,
            LockDecisionPolicy.decide(storedRevision = 0, decision = unlocked(1_999), lockMode = LockActivity.MODE_LOCKED, lockIssuedAtMs = 2_000),
        )
        assertEquals(
            "nor does an answer equal to the Lock's time",
            LockDecisionAction.RECORD_ONLY,
            LockDecisionPolicy.decide(storedRevision = 0, decision = unlocked(2_000), lockMode = LockActivity.MODE_LOCKED, lockIssuedAtMs = 2_000),
        )
        assertEquals(
            "no manual Lock: nothing to lift",
            LockDecisionAction.RECORD_ONLY,
            LockDecisionPolicy.decide(storedRevision = 0, decision = unlocked(9_000), lockMode = LockState.MODE_NONE, lockIssuedAtMs = null),
        )
    }

    @Test
    fun `a Lock stored before the update has no server time - an old answer never opens it, a fresh parent Unlock does`() {
        // The stored Lock has no issuedAt (stored by an older app): the unlocked answer is recorded but lifts nothing.
        assertEquals(
            LockDecisionAction.RECORD_ONLY,
            LockDecisionPolicy.decide(storedRevision = 0, decision = unlocked(Long.MAX_VALUE / 2), lockMode = LockActivity.MODE_LOCKED, lockIssuedAtMs = null),
        )
        // With the answer recorded, LockState is still the parent's Lock (the lift is only the command's job:
        // a fresh Unlock from the parent is applied as today through CommandDispatcher.unlock).
        LockState.set(context, LockActivity.MODE_LOCKED)
        var lifted = false
        val action = LockDecisionApplier.onPollAnswer(context, "dev-1", header("unlocked", 9_999), { lifted = true; LockState.clear(context) })
        assertEquals(LockDecisionAction.RECORD_ONLY, action)
        assertFalse("the old answer opened nothing", lifted)
        assertEquals("the Lock stays as it is", LockActivity.MODE_LOCKED, LockState.mode(context))
        // A fresh parent Unlock (the command path) clears it as today.
        LockState.clear(context)
        assertEquals(LockState.MODE_NONE, LockState.mode(context))
    }

    @Test
    fun `revision never moves backwards and a local end stays effective across a reboot`() {
        LockDecisionStore.clear(context)
        // Recorded answer 5000.
        LockDecisionApplier.onPollAnswer(context, "dev-1", header("locked", 5_000)) { }
        assertEquals(5_000L, LockDecisionStore.load(context, "dev-1").revision)
        // Older answers change nothing (even a lift attempt).
        var lifts = 0
        assertEquals(LockDecisionAction.IGNORE, LockDecisionApplier.onPollAnswer(context, "dev-1", header("unlocked", 4_999)) { lifts++ })
        assertEquals(0, lifts)
        // A local end at 6000 (the phone's own end): a locked answer at or before it is ignored, also after a "reboot"
        // (the store is on disk).
        LockDecisionStore.rememberLocalEnd(context, "dev-1", 6_000)
        assertEquals(6_000L, LockDecisionStore.load(context, "dev-1").watermark)
        assertEquals(LockDecisionAction.IGNORE, LockDecisionApplier.onPollAnswer(context, "dev-1", header("locked", 5_500)) { lifts++ })
        assertEquals(0, lifts)
        // A fresh decision later than the local end is recorded.
        assertEquals(LockDecisionAction.RECORD_ONLY, LockDecisionApplier.onPollAnswer(context, "dev-1", header("unlocked", 7_000)) { lifts++ })
        assertEquals(7_000L, LockDecisionStore.load(context, "dev-1").revision)
        assertEquals(ParentLockDecision.STATE_UNLOCKED, LockDecisionStore.load(context, "dev-1").state)
    }

    @Test
    fun `a new pairing starts with no decision`() {
        LockDecisionStore.clear(context)
        LockDecisionApplier.onPollAnswer(context, "old-device", header("locked", 9_000)) { }
        assertEquals(9_000L, LockDecisionStore.load(context, "old-device").revision)
        // The phone is paired again: a new device id holds nothing (and drops the old pairing's store).
        val fresh = LockDecisionStore.load(context, "new-device")
        assertEquals(0L, fresh.revision)
        assertEquals(0L, fresh.watermark)
        assertNull(fresh.state)
        assertEquals(0L, LockDecisionStore.load(context, "old-device").revision)
        // An old answer for the old device id finds nothing stored for this pairing and no Lock stored.
        var lifted = false
        LockDecisionApplier.onPollAnswer(context, "new-device", header("unlocked", 100)) { lifted = true }
        assertFalse(lifted)
    }

    @Test
    fun `missing or malformed answer changes nothing`() {
        LockDecisionStore.clear(context)
        LockState.set(context, LockActivity.MODE_LOCKED, issuedAtMs = 1_000)
        var lifted = false
        for (bad in listOf(null, "", "garbage", """{"state":"unlocked"}""", """{"state":"locked","revision":0}""")) {
            assertEquals(LockDecisionAction.IGNORE, LockDecisionApplier.onPollAnswer(context, "dev-1", bad) { lifted = true })
        }
        assertFalse(lifted)
        assertEquals(LockActivity.MODE_LOCKED, LockState.mode(context))
        assertEquals(0L, LockDecisionStore.load(context, "dev-1").revision)
    }

    @Test
    fun `lifted after 25 hours offline through the applier, and a newer Lock afterwards stays locked`() {
        LockDecisionStore.clear(context)
        val lockAt = 100_000L
        LockState.set(context, LockActivity.MODE_LOCKED, issuedAtMs = lockAt)
        var lifts = 0
        val action = LockDecisionApplier.onPollAnswer(
            context, "dev-1",
            header("unlocked", lockAt + 25L * 60 * 60 * 1000),
            liftManualLock = { lifts++; LockState.clear(context) },
        )
        assertEquals(LockDecisionAction.LIFT_MANUAL_LOCK, action)
        assertEquals(1, lifts)
        assertEquals(LockState.MODE_NONE, LockState.mode(context))
        val unlockedRevision = LockDecisionStore.load(context, "dev-1").revision

        // Locked again after that: the newer locked answer only records (the command raises it); an older unlock
        // than that locked revision changes nothing.
        assertEquals(LockDecisionAction.RECORD_ONLY, LockDecisionApplier.onPollAnswer(context, "dev-1", header("locked", unlockedRevision + 5)) { lifts++ })
        assertEquals(LockDecisionAction.IGNORE, LockDecisionApplier.onPollAnswer(context, "dev-1", header("unlocked", unlockedRevision + 2)) { lifts++ })
        assertEquals(1, lifts)
        assertEquals(ParentLockDecision.STATE_LOCKED, LockDecisionStore.load(context, "dev-1").state)
    }

    @Test
    fun `reconnect during bedtime - the manual Lock lifts, bedtime is never lifted or suppressed`() {
        LockDecisionStore.clear(context)
        val lockAt = 50_000L
        LockState.set(context, LockActivity.MODE_LOCKED, issuedAtMs = lockAt)
        var lifts = 0
        assertEquals(
            LockDecisionAction.LIFT_MANUAL_LOCK,
            LockDecisionApplier.onPollAnswer(context, "dev-1", header("unlocked", lockAt + 10_000), { lifts++; LockState.clear(context) }),
        )
        assertEquals(1, lifts)
        // Bedtime is rules, not the parent's Lock: `locked` decisions never raise it and an `unlocked` one never
        // suppresses it (unlike a fresh `unlock` command, which has its own bedtime rule in CommandDispatcher).
        LockState.set(context, LockActivity.MODE_BEDTIME)
        assertEquals(LockDecisionAction.RECORD_ONLY, LockDecisionApplier.onPollAnswer(context, "dev-1", header("unlocked", lockAt + 20_000)) { lifts++ })
        assertEquals("bedtime stays", LockActivity.MODE_BEDTIME, LockState.mode(context))
        assertEquals(1, lifts)
    }

    @Test
    fun `the lift goes through the #2610 path so the rules that hold without the parent's Lock come back at once`() {
        val root = listOf(File("src/main/java"), File("app/src/main/java")).first(File::exists)
        val applier = root.resolve("com/familyshield/agent/enforcement/LockDecision.kt").readText()
        assertTrue("the applier lifts through the dispatcher's clear", applier.contains("runCatching { liftManualLock() }"))
        assertTrue("then takes the shown page down and raises what still holds without it",
            applier.contains("LockRebindProcessSettle.onManualLockLifted(context)"))
        val settle = root.resolve("com/familyshield/agent/enforcement/LockRebindSettle.kt").readText()
        assertTrue("onManualLockLifted uses the settle's late-lift path on the main thread",
            settle.contains("fun onManualLockLifted(context: Context)") && settle.contains("main.post { dismissLateLiftedNow(app) }"))
        val poller = root.resolve("com/familyshield/agent/commands/CommandPoller.kt").readText()
        assertTrue("every successful poll answer applies the decision header", poller.contains("LockDecisionApplier.onPollAnswer("))
        assertTrue("reading the server's header name", poller.contains("LockDecisionApplier.HEADER"))
        assertTrue("and the header is the server's X-Lock-Decision", applier.contains("const val HEADER = \"X-Lock-Decision\""))
        val dispatcher = root.resolve("com/familyshield/agent/commands/CommandDispatcher.kt").readText()
        assertTrue("the manual lift clears only the manual overlay (no bedtime suppression)",
            dispatcher.contains("internal fun liftManualLockForDecision(): CommandOutcome = clearManualOverlay()"))
        val unlinker = root.resolve("com/familyshield/agent/network/DeviceUnlinker.kt").readText()
        assertTrue("an unlinked phone clears the decision store", unlinker.contains("LockDecisionStore.clear(context)"))
        assertTrue("the store is keyed by device id (a new pairing starts clean)",
            applier.contains("if (storedDevice != deviceId)"))
    }
}
