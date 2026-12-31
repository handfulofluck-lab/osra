package com.familyshield.agent.enforcement

import com.familyshield.agent.commands.LockActivity
import java.io.File
import java.io.IOException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1085 (osra-security#76, 7136981278; lead 8244836921; Ahmed's key conditions 8245075024): a manual lock the
 * parent already lifted must not come back when the accessibility service starts again, and the stored lock stays
 * the safe side. The settle waits at most one second from the service start on the running clock, only with a
 * connection and not again on a second start within a minute; only a clear, newer answer lifts the stored lock;
 * the ask is never cancelled by the bound, so a late answer still lifts the shown lock.
 *
 * Mutants, one per history:
 * - Lift ignored: skip the ask and raise the stored lock at once -> [lifted while dead and online].
 * - Still locked late: wait the bound before showing when the server already answered "locked" -> [still locked].
 * - No bound: wait for a slow answer instead of the one-second bound -> [no answer within the bound].
 * - Timeout cancels: cancel the ask at the bound so the eventual answer is lost -> same row (no lift).
 * - Offline waits: wait without a connection, or wait again on a second start within a minute -> [mayWait rules]
 *   and [offline or a repeated start raises at once].
 * - Error lifts: treat an error answer as lifted -> [an error answer lifts nothing].
 * - Newer lock lifted: lift on a late answer after a newer Lock was stored -> [late answer after a newer lock].
 * - Event raises in the wait: drop the gate in any raise path (accessibility event, USER_PRESENT, shade
 *   fallback) -> [a window event in the wait] and [wired on rebind].
 * - Bedtime held back: drop the rule-mode part of the gate -> [the one gate] and [wired on rebind].
 * - Other ways raise without asking: drop `StoredLockRaise` in ServiceRecovery or BootReceiver ->
 *   [the one gate] and [wired on rebind].
 * - Stale unlock: drop the `unlockLifts` guard in CommandDispatcher -> [unlockLifts rules] and [wired on rebind].
 */
class LockRebindSettleTest {

    private class Phone(lock: String? = "L1") {
        @Volatile var current: String? = lock
        val asks = AtomicInteger()
        val shown = AtomicInteger()
        val lifted = AtomicInteger()

        fun settler(scope: CoroutineScope, poll: suspend () -> Unit, waitMs: Long) = LockRebindSettler(
            scope = scope,
            targetLock = "L1",
            currentLock = { current },
            poll = { asks.incrementAndGet(); poll() },
            showStoredLock = { shown.incrementAndGet() },
            liftStoredLock = { lifted.incrementAndGet() },
            waitMs = waitMs,
        )
    }

    private fun awaitUntil(timeoutMs: Long = 2_000, condition: () -> Boolean) {
        val end = System.currentTimeMillis() + timeoutMs
        while (!condition()) {
            if (System.currentTimeMillis() > end) throw AssertionError("condition not met in $timeoutMs ms")
            Thread.sleep(5)
        }
    }

    private fun <T> withBg(block: suspend (CoroutineScope) -> T): T = runBlocking {
        val bg = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            block(bg)
        } finally {
            bg.cancel()
        }
    }

    @Test(timeout = 5_000)
    fun `lifted while dead and online - the answer leaves no lock`() = withBg { bg ->
        val phone = Phone()
        // The online answer carries the parent's waiting Unlock, newer than the stored lock; the dispatcher
        // cleared the stored lock before pollOnce returned.
        phone.settler(bg, poll = { phone.current = null }, waitMs = 1_000).settle()
        assertEquals("asked the server once", 1, phone.asks.get())
        assertEquals("no lock shown", 0, phone.shown.get())
        assertEquals("no lock to take down", 0, phone.lifted.get())
        assertNull(phone.current)
    }

    @Test(timeout = 5_000)
    fun `still locked - shown when the answer comes, not after the bound`() = withBg { bg ->
        val phone = Phone()
        val started = System.nanoTime()
        // The server answers "locked" at once (no newer Unlock; stored lock unchanged).
        phone.settler(bg, poll = {}, waitMs = 5_000).settle()
        val elapsedMs = (System.nanoTime() - started) / 1_000_000
        assertEquals("shown exactly once", 1, phone.shown.get())
        assertEquals("nothing to lift", 0, phone.lifted.get())
        assertEquals("one answer is enough", 1, phone.asks.get())
        assertTrue("shown on the answer, not after the bound (took $elapsedMs ms)", elapsedMs < 1_500)
    }

    @Test(timeout = 8_000)
    fun `no answer within the bound - stored lock shown at the bound, and the late answer lifts it`() = withBg { bg ->
        val phone = Phone()
        val answer = CompletableDeferred<Unit>()
        val started = System.nanoTime()
        val job = bg.launch { phone.settler(bg, poll = { answer.await() }, waitMs = 40).settle() }
        awaitUntil { phone.shown.get() == 1 }
        val shownMs = (System.nanoTime() - started) / 1_000_000
        assertTrue("shown at the bound, not before (took $shownMs ms)", shownMs >= 25)
        assertTrue("bounded, not waiting for the slow answer (took $shownMs ms)", shownMs < 1_500)
        assertEquals("nothing lifted without an answer", 0, phone.lifted.get())

        // The eventual valid answer was not cancelled by the bound: it clears the stored lock and lifts the shown one.
        phone.current = null
        answer.complete(Unit)
        awaitUntil { phone.lifted.get() == 1 }
        job.join()
        assertEquals("shown once, then lifted once", 1, phone.shown.get())
        assertEquals(1, phone.asks.get())
    }

    @Test(timeout = 5_000)
    fun `offline or a repeated start raises at once and still lets the first answer lift`() = withBg { bg ->
        val phone = Phone()
        val answer = CompletableDeferred<Unit>()
        val started = System.nanoTime()
        // waitMs = 0: no connection, or a second start within a minute. No waiting at all.
        val job = bg.launch { phone.settler(bg, poll = { answer.await() }, waitMs = 0).settle() }
        awaitUntil { phone.shown.get() == 1 }
        val shownMs = (System.nanoTime() - started) / 1_000_000
        assertTrue("stored lock shown at once (took $shownMs ms)", shownMs < 500)
        assertEquals(0, phone.lifted.get())
        // The first answer that arrives later lifts the shown lock.
        phone.current = null
        answer.complete(Unit)
        awaitUntil { phone.lifted.get() == 1 }
        job.join()
    }

    @Test(timeout = 5_000)
    fun `an error answer lifts nothing - stored lock shown once`() = withBg { bg ->
        val phone = Phone()
        phone.settler(bg, poll = { throw IOException("refused or offline") }, waitMs = 1_000).settle()
        assertEquals("shown once as today", 1, phone.shown.get())
        assertEquals("an error lifts nothing", 0, phone.lifted.get())
        assertEquals("still stored", "L1", phone.current)
    }

    @Test(timeout = 5_000)
    fun `late answer after a newer lock lifts nothing`() = withBg { bg ->
        // (a) The newer Lock arrives during the wait; the old answer comes later and lifts nothing.
        val phone = Phone()
        val answer = CompletableDeferred<Unit>()
        val job = bg.launch { phone.settler(bg, poll = { answer.await() }, waitMs = 40).settle() }
        awaitUntil { phone.shown.get() == 1 }
        phone.current = "L2" // a newer Lock was stored and shown by its own command
        answer.complete(Unit)
        job.join()
        assertEquals("the newer lock is not taken down", 0, phone.lifted.get())
        assertEquals("and the settle raised nothing for it", 1, phone.shown.get())

        // (b) The newer Lock is stored before the answer arrives inside the wait: neither shown nor lifted by the settle.
        val second = Phone()
        second.settler(bg, poll = { second.current = "L2" }, waitMs = 1_000).settle()
        assertEquals("a newer lock is left as it is", 0, second.shown.get())
        assertEquals("a newer lock is not taken down", 0, second.lifted.get())
    }

    @Test(timeout = 5_000)
    fun `a window event in the wait raises nothing - bedtime does, and nothing starts while lifted online`() = withBg { bg ->
        val settling = AtomicBoolean(true)
        var effective = LockActivity.MODE_LOCKED
        var overlayStarts = 0
        // An event raises through the one gate: effective mode "locked", and what holds without the parent's Lock is none.
        val event = {
            val mode = LockRebindSettlePolicy.raiseMode(effective, LockState.MODE_NONE, settling.get())
            if (mode != null && LockEnforcementPolicy.isLockingMode(mode)) overlayStarts++
        }
        assertEquals(
            "bedtime page at once when both stored and no answer yet",
            LockActivity.MODE_BEDTIME,
            LockRebindSettlePolicy.raiseMode(LockActivity.MODE_LOCKED, LockActivity.MODE_BEDTIME, settling.get()),
        )

        val phone = Phone()
        val answer = CompletableDeferred<Unit>()
        val job = bg.launch {
            try {
                phone.settler(bg, poll = { answer.await() }, waitMs = 200).settle()
            } finally {
                settling.set(false)
            }
        }
        // A window event right after the start, before the answer that lifts the manual lock.
        repeat(5) { event() }
        assertEquals("no overlay start during the wait", 0, overlayStarts)
        phone.current = null
        effective = LockState.MODE_NONE // after the answer the stored lock is gone
        answer.complete(Unit)
        awaitUntil { !settling.get() }
        job.join()
        repeat(5) { event() }
        assertEquals("and none after the answer lifted the lock", 0, overlayStarts)
        assertEquals(0, phone.shown.get())
        assertEquals(0, phone.lifted.get())
    }

    @Test
    fun `the one-second bound, connection, once per minute and newer-lock rules`() {
        assertEquals(1_000L, LockRebindSettlePolicy.WAIT_MS)
        assertEquals(60_000L, LockRebindSettlePolicy.NO_SECOND_WAIT_MS)
        assertTrue(LockRebindSettlePolicy.shouldAsk(LockActivity.MODE_LOCKED, paired = true))
        assertFalse("unpaired: no server to ask", LockRebindSettlePolicy.shouldAsk(LockActivity.MODE_LOCKED, paired = false))
        assertFalse("bedtime is rules, not the parent's lock command", LockRebindSettlePolicy.shouldAsk(LockActivity.MODE_BEDTIME, paired = true))
        assertFalse(LockRebindSettlePolicy.shouldAsk(LockState.MODE_NONE, paired = true))

        // Running clock: the wait is what is left of one second from the service start.
        assertEquals(1_000L, LockRebindSettlePolicy.waitRemainingMs(bindAtElapsedMs = 10_000, nowElapsedMs = 10_000))
        assertEquals(400L, LockRebindSettlePolicy.waitRemainingMs(bindAtElapsedMs = 10_000, nowElapsedMs = 10_600))
        assertEquals(0L, LockRebindSettlePolicy.waitRemainingMs(bindAtElapsedMs = 10_000, nowElapsedMs = 11_500))

        // Only with a connection; only inside the bound; not again within a minute of a wait.
        assertTrue(LockRebindSettlePolicy.mayWait(connected = true, bindAtElapsedMs = 10_000, nowElapsedMs = 10_000, lastWaitStartedElapsedMs = null))
        assertFalse("no connection: no wait", LockRebindSettlePolicy.mayWait(connected = false, bindAtElapsedMs = 10_000, nowElapsedMs = 10_000, lastWaitStartedElapsedMs = null))
        assertFalse("past the bound", LockRebindSettlePolicy.mayWait(connected = true, bindAtElapsedMs = 10_000, nowElapsedMs = 11_001, lastWaitStartedElapsedMs = null))
        assertFalse("a second start within a minute does not wait again", LockRebindSettlePolicy.mayWait(connected = true, bindAtElapsedMs = 50_000, nowElapsedMs = 50_000, lastWaitStartedElapsedMs = 10_000))
        assertTrue("after a minute it may wait again", LockRebindSettlePolicy.mayWait(connected = true, bindAtElapsedMs = 80_000, nowElapsedMs = 80_000, lastWaitStartedElapsedMs = 10_000))
        assertTrue("running clock reset by a reboot blocks nothing", LockRebindSettlePolicy.mayWait(connected = true, bindAtElapsedMs = 50_000, nowElapsedMs = 50_000, lastWaitStartedElapsedMs = 900_000))

        // Identity: the stored lock's store time and the server issue time of its Lock command.
        assertEquals("5:7", LockRebindSettlePolicy.identity(LockActivity.MODE_LOCKED, sinceMs = 5, issuedAtMs = 7))
        assertEquals("5:0", LockRebindSettlePolicy.identity(LockActivity.MODE_LOCKED, sinceMs = 5, issuedAtMs = null))
        assertNull(LockRebindSettlePolicy.identity(LockActivity.MODE_BEDTIME, sinceMs = 5, issuedAtMs = 7))
        assertNull(LockRebindSettlePolicy.identity(LockState.MODE_NONE, sinceMs = 5, issuedAtMs = 7))

        // Only a clear, newer Unlock lifts the stored Lock; an older one lifts nothing.
        assertTrue("newer unlock lifts", LockRebindSettlePolicy.unlockLifts(lockIssuedAtMs = 200, commandIssuedAtMs = 300))
        assertTrue("same instant lifts", LockRebindSettlePolicy.unlockLifts(lockIssuedAtMs = 200, commandIssuedAtMs = 200))
        assertFalse("older unlock lifts nothing", LockRebindSettlePolicy.unlockLifts(lockIssuedAtMs = 200, commandIssuedAtMs = 100))
        assertTrue("unknown lock time keeps the old rule", LockRebindSettlePolicy.unlockLifts(lockIssuedAtMs = null, commandIssuedAtMs = 100))
        assertTrue("unknown command time keeps the old rule", LockRebindSettlePolicy.unlockLifts(lockIssuedAtMs = 200, commandIssuedAtMs = null))

        // The one gate: the parent's manual Lock waits during the settle, bedtime raises at once, the rest as ever.
        assertNull(
            "an event does not raise the stored manual lock during the settle",
            LockRebindSettlePolicy.raiseMode(LockActivity.MODE_LOCKED, LockState.MODE_NONE, settling = true),
        )
        assertEquals(
            "after the settle it is raised as ever",
            LockActivity.MODE_LOCKED,
            LockRebindSettlePolicy.raiseMode(LockActivity.MODE_LOCKED, LockState.MODE_NONE, settling = false),
        )
        assertEquals(
            "bedtime is raised at once when both are stored and no answer has come",
            LockActivity.MODE_BEDTIME,
            LockRebindSettlePolicy.raiseMode(LockActivity.MODE_LOCKED, LockActivity.MODE_BEDTIME, settling = true),
        )
        assertEquals(
            "a bedtime effective mode is raised during the settle as ever",
            LockActivity.MODE_BEDTIME,
            LockRebindSettlePolicy.raiseMode(LockActivity.MODE_BEDTIME, LockState.MODE_NONE, settling = true),
        )
        assertEquals("no lock mode stays no lock mode", LockState.MODE_NONE, LockRebindSettlePolicy.raiseMode(LockState.MODE_NONE, LockState.MODE_NONE, settling = true))

        // The same gate for the raise paths outside the accessibility service (process-start recovery, boot receiver).
        assertNull("recovery/boot raise nothing for the manual Lock during the settle", LockRebindSettlePolicy.raiseStoredMode(LockActivity.MODE_LOCKED, LockState.MODE_NONE, settling = true))
        assertEquals("recovery/boot show the stored Lock as today outside a settle", LockActivity.MODE_LOCKED, LockRebindSettlePolicy.raiseStoredMode(LockActivity.MODE_LOCKED, LockState.MODE_NONE, settling = false))
        assertEquals("recovery/boot show bedtime at once during the settle", LockActivity.MODE_BEDTIME, LockRebindSettlePolicy.raiseStoredMode(LockActivity.MODE_LOCKED, LockActivity.MODE_BEDTIME, settling = true))
        assertEquals("a stored bedtime is never held back", LockActivity.MODE_BEDTIME, LockRebindSettlePolicy.raiseStoredMode(LockActivity.MODE_BEDTIME, LockState.MODE_NONE, settling = true))
    }

    @Test
    fun `the process-wide gate holds only the parent's lock, one settle at a time`() {
        LockRebindSettleGate.end(LockRebindSettleGate.currentToken() ?: "none")
        assertFalse(LockRebindSettleGate.isSettling())
        assertTrue("first settle takes the gate", LockRebindSettleGate.begin("t1"))
        assertFalse("one settle at a time", LockRebindSettleGate.begin("t2"))
        assertTrue(LockRebindSettleGate.isSettling())
        LockRebindSettleGate.end("other")
        assertTrue("another token does not end it", LockRebindSettleGate.isSettling())
        LockRebindSettleGate.end("t1")
        assertFalse("its own token ends it", LockRebindSettleGate.isSettling())
        assertTrue("a later start may settle again", LockRebindSettleGate.begin("t3"))
        LockRebindSettleGate.end("t3")
    }

    @Test
    fun `wired on rebind - every raise path asks the same gate and the lock keeps its issue time`() {
        val root = listOf(File("src/main/java"), File("app/src/main/java")).first(File::exists)
        val service = root.resolve("com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()
        val onConnected = service.substringAfter("override fun onServiceConnected()").substringBefore("override fun onUnbind(")
        assertTrue("onServiceConnected settles before raising", onConnected.contains("settleStoredLockOnRebind()"))
        assertFalse("no direct raise left in onServiceConnected", onConnected.contains("onUserPresentLockCheck()"))

        val settle = service.substringAfter("private fun settleStoredLockOnRebind()").substringBefore("private fun lockIdentityNow()")
        for (needle in listOf(
            "LockRebindSettlePolicy.shouldAsk(stored, paired)",
            "LockRebindSettleGate.isSettling()",
            "LockRebindSettleGate.begin(token)",
            "poller.pollOnce()",
            "LockRebindSettler(",
            "scope = serviceScope",
            "WatchdogNetworkSnapshot.read(this).hasUnderlyingInternetTransport",
            "LockRebindSettlePolicy.mayWait(connected, bindAt, bindAt, lastWait)",
            "LockRebindSettlePolicy.waitRemainingMs(bindAt,",
            "LockRebindWaitMemory.lastWaitStartedElapsed(this)",
            "LockRebindWaitMemory.rememberWaitStarted(this, bindAt)",
            "main.post { LockRebindSettleGate.end(token); onUserPresentLockCheck() }",
            "main.post { LockRebindSettleGate.end(token); dismissLateLiftedLock() }",
            "main.post { LockRebindSettleGate.end(token) }",
            "onUserPresentLockCheck()",
        )) assertTrue("settle needs: $needle", settle.contains(needle))
        assertFalse("no instance flag any more: one gate for the whole process", service.contains("settlingStoredLock"))

        val lazy = service.substringAfter("private fun dismissLateLiftedLock()").substringBefore("private fun onUserPresentLockCheck()")
        assertTrue("a late answer takes the shown lock down", lazy.contains("LockActivity.MODE_UNLOCK"))
        assertTrue("but never a newer stored lock", lazy.contains("LockState.mode(this) == LockActivity.MODE_LOCKED"))
        assertTrue("and leaves bedtime standing when it holds without the parent's lock", lazy.contains("ruleLockModeWithoutManual()") && lazy.contains("onUserPresentLockCheck()"))

        // Every path that can raise Lock in the service asks the one gate function.
        for ((name, start, end) in listOf(
            Triple("enforceLockState", "private fun enforceLockState(", "private fun clearLockBackstop()"),
            Triple("raiseLockForShadeHome", "private fun raiseLockForShadeHome(", "private fun recordE06PostHomeSlot("),
            Triple("onUserPresentLockCheck", "private fun onUserPresentLockCheck()", "private fun enforceLockState("),
        )) {
            val fn = service.substringAfter(start).substringBefore(end)
            assertTrue("$name must ask lockModeToRaise()", fn.contains("lockModeToRaise() ?: return"))
        }
        val gateFn = service.substringAfter("private fun lockModeToRaise()").substringBefore("private fun dismissLateLiftedLock()")
        assertTrue("the gate reads the process-wide settle", gateFn.contains("LockRebindSettleGate.isSettling()"))
        assertTrue("and asks what holds without the parent's lock", gateFn.contains("ruleLockModeWithoutManual()"))
        assertTrue("through the one policy rule", gateFn.contains("LockRebindSettlePolicy.raiseMode(effective, withoutManual, settling = true)"))
        assertTrue("the rule mode comes from the shared rules helper", service.contains("BedtimeLockOverrideStore.ruleModeWithoutManualLock("))

        // The raise paths outside the service ask the same gate: process-start recovery and the boot receiver.
        val recovery = root.resolve("com/familyshield/agent/recovery/ServiceRecovery.kt").readText()
        assertTrue("process-start recovery asks the one gate", recovery.contains("StoredLockRaise.modeToRaiseNow(context)"))
        assertFalse("no direct stored-mode raise left in recovery", recovery.contains("showLock(context, LockState.mode(context))"))
        val boot = root.resolve("com/familyshield/agent/receivers/BootReceiver.kt").readText()
        assertTrue("boot receiver asks the one gate", boot.contains("StoredLockRaise.modeToRaiseNow(ctx)"))
        assertFalse("no direct stored-mode raise left at boot", boot.contains("val mode = LockState.mode(ctx)"))
        val settleFile = root.resolve("com/familyshield/agent/enforcement/LockRebindSettle.kt").readText()
        assertTrue("one process-wide gate object", settleFile.contains("object LockRebindSettleGate"))
        assertTrue("outside paths go through the stored-state rule", settleFile.contains("LockRebindSettlePolicy.raiseStoredMode(stored, withoutManual, settling = true)"))
        val bedtime = root.resolve("com/familyshield/agent/enforcement/BedtimeLockPolicy.kt").readText()
        assertTrue("the rule lock without the parent's lock is computed once", bedtime.contains("fun ruleModeWithoutManualLock("))

        // The stored lock keeps its store time and the server issue time of its Lock command.
        val lockState = root.resolve("com/familyshield/agent/enforcement/LockState.kt").readText()
        assertTrue("issue time is stored with the lock", lockState.contains("putLong(KEY_ISSUED_AT, issuedAtMs)"))
        assertTrue("issue time is cleared with the lock", lockState.contains(".remove(KEY_ISSUED_AT)"))
        assertTrue("issue time can be read", lockState.contains("fun issuedAtMs(context: Context): Long?"))
        assertTrue("store time can be read", lockState.contains("fun sinceMs(context: Context): Long"))
        val dispatcher = root.resolve("com/familyshield/agent/commands/CommandDispatcher.kt").readText()
        assertTrue("the dispatcher records the Lock's issue time", dispatcher.contains("issuedAtMs = commandIssuedAtMs(issuedAtIso)"))
        assertTrue("an older Unlock lifts nothing (unlock)", dispatcher.substringAfter("private fun unlock(").substringBefore("private fun resume(").contains("unlockMayLift(issuedAtIso)"))
        assertTrue("an older Resume lifts nothing", dispatcher.substringAfter("private fun resume(").substringBefore("private fun unlockMayLift(").contains("unlockMayLift(issuedAtIso)"))
        assertTrue("the one rule is the policy's", dispatcher.substringAfter("private fun unlockMayLift(").contains("LockRebindSettlePolicy.unlockLifts("))
    }
}
