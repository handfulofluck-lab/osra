package com.familyshield.agent.enforcement

import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.commands.LockSosReturnPolicy
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.network.dto.ScreenTimeRuleDto
import java.io.File
import java.time.ZonedDateTime
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * #1085 (osra-security#76, 7136981278; lead 8244836921; Ahmed's key conditions 8245075024, 8245363689 and
 * 8245715530): a manual lock the parent already lifted must not come back when the accessibility service starts
 * again, and the stored lock stays the safe side. The settle waits at most one second on the running clock, only
 * with a connection and not again on a second start within a minute; only a clear, newer answer lifts the stored
 * lock; the ask is never cancelled by the bound, so a late answer still lifts the shown lock. The settle belongs
 * to the process: whichever comes first, a process start or a service start, opens the one gate and asks the
 * server once for the process; the gate ends by itself at the bound; a second service start takes it over.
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
 * - Gate stays closed (Ahmed point 1): no time limit on the gate -> [begin with nobody calling end].
 * - Second start raises nothing (Ahmed point 2): refuse a new token while settling, or return without raising
 *   -> [a second service start within the second takes the gate over] and the action rows.
 * - Process start does not ask (Ahmed point 3): gate closed only at service bind -> [recovery first, service
 *   300 ms later] and [recovery first without the service and without an answer].
 * - "Once for the process" stops service starts too (Ahmed 8246208754 point 1): ranThisProcess applied to the
 *   service start -> the action rows and [a service start asks every time].
 * - The start does not ask the gate (Ahmed 8246208754 point 2): caller returns when the settle took the raise ->
 *   [both stored, a start, no window event, no answer yet] and the wiring row.
 * - A lift inside the second does nothing when nothing was shown -> [both stored, the answer lifts after 200 ms].
 * - The display boundary trusts the stored manual Lock during a settle (Codex 8253967797 point 1) ->
 *   [the screen policy shows the effective reason during a settle].
 * - The bedtime Unlock is decided by age instead of #1445 (Codex points 2) -> [the 1445 decision ...]; a page that
 *   closed during the wait loses the raise at the deadline -> [page closed during the wait ...].
 * - A taken-over settle shows too: drop the ownerToken check -> [a second service start within the second] at
 *   its 1.3 s mark (the old bound passing raises the stored lock a second time).
 */
class LockRebindSettleTest {

    @Before
    fun freshGate() {
        LockRebindSettleGate.clock = { 0L }
        LockRebindSettleGate.resetForTest()
    }

    @After
    fun restoreGate() {
        LockRebindSettleGate.clock = { android.os.SystemClock.elapsedRealtime() }
        LockRebindSettleGate.resetForTest()
    }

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

    /**
     * The process-owned coordinator with its Android side replaced by a small page model; the gate is the real one.
     * [serviceStart] and [processStart] run the two callers' real order (Ahmed 8246208754 point 2): the start asks
     * the process settle, then always goes through the gated raise — AMS `settleStoredLockOnRebind` then
     * `onUserPresentLockCheck`, ServiceRecovery `onProcessStart` then `StoredLockRaise.modeToRaiseNow`.
     */
    private class ProcessHarness(scope: CoroutineScope, pollImpl: suspend () -> Unit) {
        val now = AtomicLong(50_000)
        @Volatile var lock: String? = "L1"
        @Volatile var connected: Boolean = true
        @Volatile var lastWait: Long? = null
        @Volatile var pollImpl: suspend () -> Unit = pollImpl
        /** What holds without the parent's Lock now: bedtime, or none. */
        @Volatile var ruleMode: String = LockState.MODE_NONE
        /** The fixed log lines the settle wrote (no child data). */
        val logs = CopyOnWriteArrayList<String>()
        /** The page on screen now, null when none; the lock page or the bedtime page. */
        @Volatile var page: String? = null
        /** How often the settle itself raised the stored Lock. */
        val shown = AtomicInteger()
        /** How often an answer made the settle take down and look once at what holds without the parent's Lock. */
        val lifted = AtomicInteger()
        val remembered = mutableListOf<Long>()

        val coordinator = LockRebindSettleCoordinator(
            scope = scope,
            clock = { now.get() },
            connected = { connected },
            lastWaitStarted = { lastWait },
            rememberWaitStarted = { ms -> lastWait = ms; remembered.add(ms) },
            poll = { pollImpl() },
            currentLock = { lock },
            showStoredLock = {
                shown.incrementAndGet()
                page = LockActivity.MODE_LOCKED
            },
            liftStoredLock = {
                lifted.incrementAndGet()
                // The dispatcher's Unlock already dismissed a showing overlay (and a suppression of tonight's window
                // is evaluated by the store before the rule mode is read). Then dismissLateLiftedNow looks once: a
                // newer stored Lock is not ours to take down; bedtime that holds without the parent's Lock stands.
                page = null
                if (lock == null && ruleMode == LockActivity.MODE_BEDTIME) {
                    raiseThroughGate(LockActivity.MODE_BEDTIME)
                }
            },
            log = { line -> synchronized(logs) { logs.add(line) } },
        )

        fun trigger(trigger: SettleTrigger): SettleAction =
            coordinator.onTrigger(trigger, LockActivity.MODE_LOCKED, paired = true)

        /** AMS's order: onServiceStart, then always onUserPresentLockCheck (through the gate). */
        fun serviceStart(): SettleAction {
            val action = trigger(SettleTrigger.SERVICE_START)
            raiseThroughGate(LockActivity.MODE_LOCKED)
            return action
        }

        /** ServiceRecovery's order: onProcessStart, then always StoredLockRaise.modeToRaiseNow (through the gate). */
        fun processStart(): SettleAction {
            val action = trigger(SettleTrigger.PROCESS_START)
            raiseThroughGate(LockActivity.MODE_LOCKED)
            return action
        }

        /** One gated raise: what the stored state gives now, held or answered by the one gate. */
        fun raiseThroughGate(effective: String): String? {
            val mode = LockRebindSettlePolicy.raiseMode(effective, ruleMode, LockRebindSettleGate.isSettling())
            if (mode != null && LockEnforcementPolicy.isLockingMode(mode)) page = mode
            return mode
        }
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
            bg.coroutineContext.job.cancelAndJoin()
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
        assertEquals("the lift path looked once; nothing was shown to take down", 1, phone.lifted.get())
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
        val settling = java.util.concurrent.atomic.AtomicBoolean(true)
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
        assertEquals("the lift path looked once after the answer", 1, phone.lifted.get())
    }

    @Test(timeout = 5_000)
    fun `begin with nobody calling end - one second later the stored Lock is raised`() {
        val now = AtomicLong(10_000)
        LockRebindSettleGate.clock = { now.get() }
        LockRebindSettleGate.begin("L1:7#1")
        assertTrue("the gate is held at the start", LockRebindSettleGate.isSettling())
        assertEquals("L1:7#1", LockRebindSettleGate.currentToken())
        assertNull(
            "inside the second a window event raises nothing for the parent's Lock",
            LockRebindSettlePolicy.raiseMode(LockActivity.MODE_LOCKED, LockState.MODE_NONE, LockRebindSettleGate.isSettling()),
        )

        // Ahmed point 1: nobody calls end — a destroyed service, a coroutine that never started. At the bound the
        // gate ends by itself and the stored lock is raised.
        now.addAndGet(999)
        assertTrue("still held inside the one second", LockRebindSettleGate.isSettling())
        now.addAndGet(1)
        assertFalse("the gate ended by itself at the bound", LockRebindSettleGate.isSettling())
        assertNull("and its token is gone", LockRebindSettleGate.currentToken())
        assertEquals(
            "one second later the stored Lock is raised",
            LockActivity.MODE_LOCKED,
            LockRebindSettlePolicy.raiseMode(LockActivity.MODE_LOCKED, LockState.MODE_NONE, LockRebindSettleGate.isSettling()),
        )

        // Planted fault: a gate with no time limit stays closed and the stored Lock is never raised.
        assertNull(
            "planted fault (no time limit) keeps the lock held forever",
            LockRebindSettlePolicy.raiseMode(LockActivity.MODE_LOCKED, LockState.MODE_NONE, settling = true),
        )
    }

    @Test(timeout = 5_000)
    fun `a new start takes the gate over with its own token and only its own token ends it`() {
        LockRebindSettleGate.begin("t1")
        LockRebindSettleGate.begin("t2") // a second start takes over
        assertEquals("t2", LockRebindSettleGate.currentToken())
        LockRebindSettleGate.end("t1")
        assertTrue("the older token's end leaves the newer settle's gate held", LockRebindSettleGate.isSettling())
        LockRebindSettleGate.end("other")
        assertTrue("another token does not end it", LockRebindSettleGate.isSettling())
        LockRebindSettleGate.end("t2")
        assertFalse("its own token ends it", LockRebindSettleGate.isSettling())
    }

    @Test
    fun `the action rules - a process start settles once, a service start asks every time, a second service start takes over`() {
        fun act(
            trigger: SettleTrigger,
            stored: String = LockActivity.MODE_LOCKED,
            paired: Boolean = true,
            settling: Boolean = false,
            ownerIsService: Boolean = false,
            ran: Boolean = false,
            mayWait: Boolean = true,
        ) = LockRebindSettlePolicy.action(trigger, stored, paired, settling, ownerIsService, ran, mayWait)

        // Fresh process: both a process start and a service start settle, once; they wait only when mayWait.
        assertEquals(SettleAction.START_WAIT, act(SettleTrigger.SERVICE_START))
        assertEquals(SettleAction.START_WAIT, act(SettleTrigger.PROCESS_START))
        assertEquals(SettleAction.START_NOW, act(SettleTrigger.SERVICE_START, mayWait = false))
        assertEquals(SettleAction.START_NOW, act(SettleTrigger.PROCESS_START, mayWait = false))

        // A settle already started by the process start: any later start defers to it (its own raise at the bound).
        assertEquals(SettleAction.DEFER, act(SettleTrigger.SERVICE_START, settling = true, ownerIsService = false))
        assertEquals(SettleAction.DEFER, act(SettleTrigger.PROCESS_START, settling = true, ownerIsService = false))

        // A second service start while a service settle holds the gate takes it over and raises at once.
        assertEquals(SettleAction.TAKEOVER_NOW, act(SettleTrigger.SERVICE_START, settling = true, ownerIsService = true, ran = true, mayWait = false))
        // A process start while only a service settle runs defers to it.
        assertEquals(SettleAction.DEFER, act(SettleTrigger.PROCESS_START, settling = true, ownerIsService = true))

        // The process start settles once for the process; a service start asks every time (Ahmed 8246208754 point 1).
        assertEquals("a later process start raises as today", SettleAction.NORMAL, act(SettleTrigger.PROCESS_START, ran = true))
        assertEquals("a service start in the same process waits again after a minute", SettleAction.START_WAIT, act(SettleTrigger.SERVICE_START, ran = true, mayWait = true))
        assertEquals("and inside the minute it raises at once and keeps listening", SettleAction.START_NOW, act(SettleTrigger.SERVICE_START, ran = true, mayWait = false))
        // Planted fault: if ranThisProcess stopped the service start too, a later service start would be NORMAL
        // and the two rows above would fail.
        assertTrue(
            "planted fault (ranThisProcess stops the service start too) is caught by the rows above",
            act(SettleTrigger.SERVICE_START, ran = true, mayWait = true) != SettleAction.NORMAL,
        )

        // Only the stored manual Lock on a paired phone is settled at all.
        assertEquals(SettleAction.NORMAL, act(SettleTrigger.SERVICE_START, stored = LockActivity.MODE_BEDTIME))
        assertEquals(SettleAction.NORMAL, act(SettleTrigger.PROCESS_START, stored = LockState.MODE_NONE))
        assertEquals(SettleAction.NORMAL, act(SettleTrigger.SERVICE_START, paired = false))
    }

    @Test(timeout = 6_000)
    fun `a second service start within the second takes the gate over and the lock is up`() = withBg { bg ->
        val never = CompletableDeferred<Unit>()
        val p = ProcessHarness(bg, pollImpl = { never.await() })
        LockRebindSettleGate.clock = { p.now.get() }

        // First start at 50 000: waits (connected, first wait).
        assertEquals(SettleAction.START_WAIT, p.trigger(SettleTrigger.SERVICE_START))
        assertTrue(LockRebindSettleGate.isSettling())
        assertEquals(50_000L, p.lastWait)
        // The service is destroyed 100 ms later. The settle belongs to the process: its gate and ask carry on,
        // and nothing is raised while the ask is still on its way.
        p.now.addAndGet(100)
        assertEquals("nothing raised yet", 0, p.shown.get())
        assertNull(
            "a window event raises nothing during the second",
            LockRebindSettlePolicy.raiseMode(LockActivity.MODE_LOCKED, LockState.MODE_NONE, LockRebindSettleGate.isSettling()),
        )

        // A second start at 400 ms: inside the second and within a minute of the first wait. It takes the gate
        // over with its own token, does not wait, and the stored Lock is up at once.
        p.now.addAndGet(300)
        assertEquals(SettleAction.TAKEOVER_NOW, p.trigger(SettleTrigger.SERVICE_START))
        awaitUntil { p.shown.get() == 1 }
        assertEquals("the stored lock page is up", LockActivity.MODE_LOCKED, p.page)
        assertFalse("the gate is open once the stored lock is shown", LockRebindSettleGate.isSettling())
        assertEquals("no second wait was remembered", listOf(50_000L), p.remembered)

        // Biso 8246849249: the taken-over settle's own bound passes here (1 s on the real clock). It must never show
        // a second time: the settle that took the gate over owns the raise, so the stored lock is raised exactly once.
        Thread.sleep(1_300)
        assertEquals("the taken-over settle showed nothing when its bound passed", 1, p.shown.get())
        assertEquals("and the lock page is still the one page", LockActivity.MODE_LOCKED, p.page)

        // The first answer, when it comes later, still lifts the shown lock. Both settles (the taken-over one and
        // the one that took the gate over) hear the same answer and call the idempotent lift path, so the lift
        // count is 1 or 2 — never 0.
        p.lock = null
        never.complete(Unit)
        awaitUntil { p.lifted.get() >= 1 }
        assertNull("the lifted lock leaves no page", p.page)
        assertTrue("the lift path ran at most once per settle", p.lifted.get() in 1..2)
        assertEquals("still shown exactly once", 1, p.shown.get())
    }

    @Test(timeout = 6_000)
    fun `recovery first, service 300 ms later, an Unlock waiting - no Lock start at all`() = withBg { bg ->
        var effective = LockActivity.MODE_LOCKED
        var overlayStarts = 0
        fun event() {
            val mode = LockRebindSettlePolicy.raiseMode(effective, LockState.MODE_NONE, LockRebindSettleGate.isSettling())
            if (mode != null && LockEnforcementPolicy.isLockingMode(mode)) overlayStarts++
        }

        val answer = CompletableDeferred<Unit>()
        val p = ProcessHarness(bg, pollImpl = { answer.await() })
        LockRebindSettleGate.clock = { p.now.get() }

        // Ahmed point 3: the process start (recovery) comes first and opens the gate.
        assertEquals(SettleAction.START_WAIT, p.trigger(SettleTrigger.PROCESS_START))
        event()
        assertEquals("no Lock start from the process start", 0, overlayStarts)

        // The accessibility service connects 300 ms later: it defers to the settle the process already owns.
        p.now.addAndGet(300)
        assertEquals(SettleAction.DEFER, p.trigger(SettleTrigger.SERVICE_START))
        repeat(5) { event() }
        assertEquals("no Lock start when the service connects during the process settle", 0, overlayStarts)

        // The Unlock arrives inside the second and clears the stored lock through the dispatcher.
        p.lock = null
        effective = LockState.MODE_NONE
        answer.complete(Unit)
        awaitUntil { !LockRebindSettleGate.isSettling() }
        repeat(5) { event() }
        assertEquals("no Lock start at all", 0, overlayStarts)
        assertEquals("no Lock shown by the settle", 0, p.shown.get())
        assertEquals("the lift path looked once and found nothing to raise", 1, p.lifted.get())
        assertNull("and no page was raised", p.page)
    }

    @Test(timeout = 8_000)
    fun `recovery first without the service and without an answer - the stored lock is shown after one second`() = withBg { bg ->
        val answer = CompletableDeferred<Unit>()
        val p = ProcessHarness(bg, pollImpl = { answer.await() })
        LockRebindSettleGate.clock = { p.now.get() }

        val started = System.nanoTime()
        assertEquals(SettleAction.START_WAIT, p.trigger(SettleTrigger.PROCESS_START))
        // Before the bound: nothing raised, the gate holds the parent's Lock.
        Thread.sleep(200)
        assertEquals("not before the bound", 0, p.shown.get())
        assertNull(
            "the gate holds the parent's Lock during the second",
            LockRebindSettlePolicy.raiseMode(LockActivity.MODE_LOCKED, LockState.MODE_NONE, LockRebindSettleGate.isSettling()),
        )
        awaitUntil(timeoutMs = 3_000) { p.shown.get() == 1 }
        val shownMs = (System.nanoTime() - started) / 1_000_000
        assertTrue("shown at the bound, not before (took $shownMs ms)", shownMs >= 900)
        assertTrue("bounded, not waiting for the slow answer (took $shownMs ms)", shownMs < 2_500)
        assertFalse("the gate is open once the stored lock is shown", LockRebindSettleGate.isSettling())
        assertEquals("shown exactly once", 1, p.shown.get())

        // The first answer that arrives later lifts the shown lock.
        p.lock = null
        answer.complete(Unit)
        awaitUntil { p.lifted.get() == 1 }
        assertEquals(1, p.shown.get())
    }

    @Test(timeout = 6_000)
    fun `offline start or a second start within a minute raises at once and the first answer lifts`() = withBg { bg ->
        // Offline: no wait, shown at once, and the ask keeps listening.
        val offlineAnswer = CompletableDeferred<Unit>()
        val offline = ProcessHarness(bg, pollImpl = { offlineAnswer.await() })
        LockRebindSettleGate.clock = { offline.now.get() }
        offline.connected = false
        val started = System.nanoTime()
        assertEquals("no connection: no wait", SettleAction.START_NOW, offline.trigger(SettleTrigger.SERVICE_START))
        awaitUntil { offline.shown.get() == 1 }
        val shownMs = (System.nanoTime() - started) / 1_000_000
        assertTrue("stored lock shown at once (took $shownMs ms)", shownMs < 500)
        assertTrue("an offline start remembers no wait", offline.remembered.isEmpty())
        offline.lock = null
        offlineAnswer.complete(Unit)
        awaitUntil { offline.lifted.get() == 1 }

        // A fresh process within a minute of a wait: no wait again, shown at once.
        val waited = ProcessHarness(bg, pollImpl = { CompletableDeferred<Unit>().await() })
        LockRebindSettleGate.clock = { waited.now.get() }
        waited.lastWait = waited.now.get() - 10_000
        assertEquals("second start within a minute: no wait", SettleAction.START_NOW, waited.trigger(SettleTrigger.SERVICE_START))
        awaitUntil { waited.shown.get() == 1 }
        assertTrue("no new wait remembered", waited.remembered.isEmpty())
    }

    @Test(timeout = 6_000)
    fun `a service start asks every time - the service away and back ten minutes later with an Unlock waiting starts no Lock`() = withBg { bg ->
        val p = ProcessHarness(bg, pollImpl = { /* answer at once: still locked */ })
        LockRebindSettleGate.clock = { p.now.get() }
        assertEquals(SettleAction.START_WAIT, p.trigger(SettleTrigger.SERVICE_START))
        awaitUntil { p.shown.get() == 1 }
        assertEquals("shown on the answer, not after the bound", 1, p.shown.get())
        assertFalse("the settle ended the gate", LockRebindSettleGate.isSettling())
        awaitUntil { p.logs.contains("gate ended") }
        // The process start settles once for the process: a later one raises as today, no second wait.
        assertEquals(SettleAction.NORMAL, p.trigger(SettleTrigger.PROCESS_START))

        // Ahmed 8246208754 point 1: ten minutes later the service is away and back (the process lived on), with an
        // Unlock waiting in the answer. A service start asks again, waits again, and no Lock is started.
        synchronized(p.logs) { p.logs.clear() }
        p.shown.set(0)
        p.lifted.set(0)
        p.page = null
        p.now.addAndGet(10 * 60_000L)
        val answer = CompletableDeferred<Unit>()
        p.pollImpl = { answer.await() }
        assertEquals("a service start in the same process asks again", SettleAction.START_WAIT, p.trigger(SettleTrigger.SERVICE_START))
        assertTrue("the gate holds the parent's Lock during the second", LockRebindSettleGate.isSettling())
        p.lock = null
        answer.complete(Unit)
        awaitUntil { p.logs.contains("gate ended") }
        assertFalse("the second settle ended the gate", LockRebindSettleGate.isSettling())
        assertEquals("no Lock start", 0, p.shown.get())
        assertEquals("the lift path looked once", 1, p.lifted.get())
        assertNull("and no page is up", p.page)
    }

    @Test(timeout = 6_000)
    fun `both stored, a start, no window event, no answer yet - the bedtime page is up at once`() = withBg { bg ->
        // AMS's order: the service start asks the settle, then always the gated raise. No window event.
        val never = CompletableDeferred<Unit>()
        val viaService = ProcessHarness(bg, pollImpl = { never.await() })
        LockRebindSettleGate.clock = { viaService.now.get() }
        viaService.ruleMode = LockActivity.MODE_BEDTIME
        assertEquals(SettleAction.START_WAIT, viaService.serviceStart())
        assertEquals("the bedtime page is up at once from the service start", LockActivity.MODE_BEDTIME, viaService.page)
        assertEquals("and not the parent's Lock", 0, viaService.shown.get())

        // ServiceRecovery's order: the process start asks the settle, then always the gated raise. No window event.
        LockRebindSettleGate.resetForTest()
        val never2 = CompletableDeferred<Unit>()
        val viaRecovery = ProcessHarness(bg, pollImpl = { never2.await() })
        LockRebindSettleGate.clock = { viaRecovery.now.get() }
        viaRecovery.ruleMode = LockActivity.MODE_BEDTIME
        assertEquals(SettleAction.START_WAIT, viaRecovery.processStart())
        assertEquals("the bedtime page is up at once from the process start", LockActivity.MODE_BEDTIME, viaRecovery.page)
        assertEquals("and not the parent's Lock", 0, viaRecovery.shown.get())

        // Planted fault: a start that returns when the settle took the raise never asks the gate; the page stays
        // empty and the two rows above fail.
        LockRebindSettleGate.resetForTest()
        val mutant = ProcessHarness(bg, pollImpl = { CompletableDeferred<Unit>().await() })
        LockRebindSettleGate.clock = { mutant.now.get() }
        mutant.ruleMode = LockActivity.MODE_BEDTIME
        assertTrue("the settle took the raise", mutant.trigger(SettleTrigger.PROCESS_START) != SettleAction.NORMAL)
        assertNull("planted fault (the start returns on handled): bedtime never shown", mutant.page)
    }

    @Test(timeout = 6_000)
    fun `both stored, the answer lifts after 200 ms, no window event - the bedtime page stands`() = withBg { bg ->
        val answer = CompletableDeferred<Unit>()
        val p = ProcessHarness(bg, pollImpl = { answer.await() })
        LockRebindSettleGate.clock = { p.now.get() }
        p.ruleMode = LockActivity.MODE_BEDTIME
        // AMS's order: the service start raises the bedtime page at once through the one gate.
        assertEquals(SettleAction.START_WAIT, p.serviceStart())
        assertEquals(LockActivity.MODE_BEDTIME, p.page)
        assertEquals("the settle showed nothing itself", 0, p.shown.get())

        // 200 ms later the answer carries the Unlock: the dispatcher clears the stored Lock and dismisses the showing
        // page; the settle's lift path then looks once at what still holds without the parent's Lock.
        Thread.sleep(200)
        p.now.addAndGet(200)
        p.lock = null
        answer.complete(Unit)
        awaitUntil { p.lifted.get() == 1 }
        assertFalse("the settle ended the gate", LockRebindSettleGate.isSettling())
        assertEquals("nothing was shown by the settle before the lift (a lift gated on shown would fail here)", 0, p.shown.get())
        assertEquals("the bedtime page stands after the lift", LockActivity.MODE_BEDTIME, p.page)

        // The same order from the process start (ServiceRecovery).
        LockRebindSettleGate.resetForTest()
        val answer2 = CompletableDeferred<Unit>()
        val r = ProcessHarness(bg, pollImpl = { answer2.await() })
        LockRebindSettleGate.clock = { r.now.get() }
        r.ruleMode = LockActivity.MODE_BEDTIME
        assertEquals(SettleAction.START_WAIT, r.processStart())
        assertEquals(LockActivity.MODE_BEDTIME, r.page)
        r.lock = null
        answer2.complete(Unit)
        awaitUntil { r.lifted.get() == 1 }
        assertEquals("the bedtime page stands after the lift from the process start", LockActivity.MODE_BEDTIME, r.page)
        assertEquals("nothing was shown by the settle before the lift", 0, r.shown.get())
    }

    @Test(timeout = 6_000)
    fun `receiver first, recovery 100 ms later, an Unlock waiting - no Lock start`() = withBg { bg ->
        val answer = CompletableDeferred<Unit>()
        val p = ProcessHarness(bg, pollImpl = { answer.await() })
        LockRebindSettleGate.clock = { p.now.get() }
        // BootReceiver's lock step: it opens the gate first (onProcessStart), then asks the gate.
        assertEquals(SettleAction.START_WAIT, p.trigger(SettleTrigger.PROCESS_START))
        assertNull(
            "the receiver asks the gate inside the settle: nothing raised, no window event needed",
            p.raiseThroughGate(LockActivity.MODE_LOCKED),
        )
        assertNull(p.page)
        // 100 ms later ServiceRecovery runs (another process start): it defers to the running settle.
        p.now.addAndGet(100)
        assertEquals(SettleAction.DEFER, p.trigger(SettleTrigger.PROCESS_START))
        assertNull("recovery asks the gate too: still nothing raised", p.raiseThroughGate(LockActivity.MODE_LOCKED))
        assertNull("no Lock start", p.page)
        // The Unlock answers inside the second: the stored lock is gone, nothing was ever shown.
        p.lock = null
        answer.complete(Unit)
        awaitUntil { !LockRebindSettleGate.isSettling() }
        assertEquals("no Lock start at all", 0, p.shown.get())
        assertNull(p.page)

        // Planted fault: a receiver that asks the gate without opening it raises the stored Lock at once.
        LockRebindSettleGate.resetForTest()
        val mutant = ProcessHarness(bg, pollImpl = { CompletableDeferred<Unit>().await() })
        LockRebindSettleGate.clock = { mutant.now.get() }
        assertEquals(
            "planted fault (receiver asks without opening the gate) raises the stored Lock",
            LockActivity.MODE_LOCKED,
            mutant.raiseThroughGate(LockActivity.MODE_LOCKED),
        )
        assertEquals(LockActivity.MODE_LOCKED, mutant.page)
    }

    @Test(timeout = 6_000)
    fun `the settle logs gate opened, question sent, answer read, lock raised or lifted - fixed words only`() = withBg { bg ->
        val p = ProcessHarness(bg, pollImpl = { /* answer at once: still locked */ })
        LockRebindSettleGate.clock = { p.now.get() }
        assertEquals(SettleAction.START_WAIT, p.trigger(SettleTrigger.SERVICE_START))
        awaitUntil { p.logs.contains("gate ended") }
        for (needle in listOf("gate opened waitMs=1000", "question sent", "answer read ok", "lock raised", "gate ended")) {
            assertTrue("log must contain: $needle (got ${p.logs})", p.logs.contains(needle))
        }
        assertFalse(p.logs.any { it.contains("lock raised") && p.logs.count { line -> line == "lock raised" } > 1 })

        // An answer that lifts logs "lifted" instead of "lock raised"; an error answer logs the error word.
        LockRebindSettleGate.resetForTest()
        val holder = arrayOfNulls<ProcessHarness>(1)
        val q = ProcessHarness(bg, pollImpl = { holder[0]!!.lock = null })
        holder[0] = q
        LockRebindSettleGate.clock = { q.now.get() }
        assertEquals(SettleAction.START_WAIT, q.trigger(SettleTrigger.PROCESS_START))
        awaitUntil { q.logs.contains("gate ended") }
        assertTrue(q.logs.contains("lifted"))
        assertFalse(q.logs.contains("lock raised"))

        LockRebindSettleGate.resetForTest()
        val r = ProcessHarness(bg, pollImpl = { throw IOException("refused") })
        LockRebindSettleGate.clock = { r.now.get() }
        assertEquals(SettleAction.START_WAIT, r.trigger(SettleTrigger.PROCESS_START))
        awaitUntil { r.logs.contains("gate ended") }
        assertTrue("an error answer logs the error word", r.logs.contains("answer read error"))
        for (h in listOf(p, q, r)) {
            for (line in h.logs) {
                assertFalse("no child data in the log: $line", line.any { it.isDigit() } && !line.startsWith("gate opened waitMs="))
            }
        }
    }

    @Test
    fun `the 1445 decision - the same 150 ms delay suppresses bedtime inside the window only, never before it`() {
        val rs = RuleSetDto(
            id = "r-1",
            childId = "c-1",
            screenTime = ScreenTimeRuleDto(bedtimeStart = "21:00", bedtimeEnd = "07:00"),
        )
        val zone = java.time.ZoneId.of("UTC")
        // Same 150 ms delay in both directions: issued before the window vs issued and handled inside it.
        val handledInside = ZonedDateTime.of(2026, 12, 3, 21, 0, 0, 50_000_000, zone)
        val issuedBeforeWindow = handledInside.minusNanos(150_000_000) // 20:59:59.900, before the window
        val handledBefore = ZonedDateTime.of(2026, 12, 3, 20, 59, 59, 950_000_000, zone)
        val issuedBefore = handledBefore.minusNanos(150_000_000)
        assertNull(
            "issued before bedtime and handled 150 ms into it must NOT suppress tonight's bedtime",
            BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(rs, "unlock", issuedBeforeWindow.toInstant().toString(), handledInside),
        )
        assertNull(
            "both instants before bedtime: no window to suppress",
            BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(rs, "unlock", issuedBefore.toInstant().toString(), handledBefore),
        )
        val bothInsideHandled = ZonedDateTime.of(2026, 12, 3, 21, 0, 0, 150_000_000, zone)
        val bothInsideIssued = bothInsideHandled.minusNanos(150_000_000) // 21:00:00.000, inside
        assertEquals(
            "issued and handled inside the same window (150 ms apart) suppress exactly that window",
            "2026-12-03|21:00-07:00",
            BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(rs, "unlock", bothInsideIssued.toInstant().toString(), bothInsideHandled),
        )
        assertNull(
            "no rules yet: #1445 cannot decide — same as main; late rules stay out of this change (lead 8254016351 point 3)",
            BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(null, "unlock", bothInsideIssued.toInstant().toString(), bothInsideHandled),
        )
    }

    @Test
    fun `the screen policy shows the effective reason during a settle - bedtime at once, a newer Lock wins, stored decides outside`() {
        // Both stored: manual Lock + bedtime due; the lock the settle is about (same identity) is held back, so the
        // rule-only mode decides -> bedtime shows, through the real LockScreenPolicy.
        assertEquals(
            LockActivity.MODE_BEDTIME,
            LockScreenPolicy.heldBackDisplayMode(LockActivity.MODE_LOCKED, "5:7", "5:7", LockActivity.MODE_BEDTIME),
        )
        assertEquals(
            "the visible reason through the real screen policy",
            LockScreenPolicy.Decision.Show(LockActivity.MODE_BEDTIME),
            LockScreenPolicy.resolve(
                LockScreenPolicy.heldBackDisplayMode(LockActivity.MODE_LOCKED, "5:7", "5:7", LockActivity.MODE_BEDTIME),
                LockActivity.MODE_LOCKED,
            ),
        )
        // Both stored, no bedtime rule: nothing of ours shows while waiting; the intent is never trusted alone.
        val noneDuringSettle = LockScreenPolicy.heldBackDisplayMode(LockActivity.MODE_LOCKED, "5:7", "5:7", LockState.MODE_NONE)
        assertEquals(LockState.MODE_NONE, noneDuringSettle)
        assertEquals(LockScreenPolicy.Decision.Finish, LockScreenPolicy.resolve(noneDuringSettle, LockActivity.MODE_LOCKED))
        // A newer Lock (different identity from the settling one) is not held back: storage stays authoritative.
        assertNull(
            "a newer Lock is not the settling target: the stored Lock wins",
            LockScreenPolicy.heldBackDisplayMode(LockActivity.MODE_LOCKED, "6:9", "5:7", LockActivity.MODE_BEDTIME),
        )
        assertEquals(LockScreenPolicy.Decision.Show(LockActivity.MODE_LOCKED), LockScreenPolicy.resolve(LockActivity.MODE_LOCKED, LockActivity.MODE_BEDTIME))
        // Outside a settle nothing is held back: storage decides as before.
        assertNull(LockScreenPolicy.heldBackDisplayMode(LockActivity.MODE_LOCKED, "5:7", null, LockActivity.MODE_BEDTIME))
        assertEquals(LockScreenPolicy.Decision.Show(LockActivity.MODE_LOCKED), LockScreenPolicy.resolve(LockActivity.MODE_LOCKED, LockActivity.MODE_BEDTIME))
        // A manual Lock is the only mode this helper touches; without one the normal effective lookup decides.
        assertNull(LockScreenPolicy.heldBackDisplayMode(LockState.MODE_NONE, null, "5:7", LockActivity.MODE_BEDTIME))
        // Manual Lock cleared by a handled Unlock: an Unlock before bedtime leaves bedtime standing; an Unlock inside
        // bedtime suppresses that window, so the rule mode is none and both are gone.
        assertEquals(LockScreenPolicy.Decision.Show(LockActivity.MODE_BEDTIME), LockScreenPolicy.resolve(LockActivity.MODE_BEDTIME, LockActivity.MODE_LOCKED))
        assertEquals("an Unlock inside bedtime leaves nothing on screen", LockScreenPolicy.Decision.Finish, LockScreenPolicy.resolve(LockState.MODE_NONE, LockActivity.MODE_BEDTIME))
    }

    @Test
    fun `SOS return during the wait - a newer Lock is back at once, the settling Lock is held back`() {
        // A newer Lock stored during the wait (identity differs from the settling one): not held back, returned at once.
        val newerIdentity = LockRebindSettlePolicy.identity(LockActivity.MODE_LOCKED, 6, 9)
        val heldNewer = LockScreenPolicy.heldBackDisplayMode(LockActivity.MODE_LOCKED, newerIdentity, "5:7", LockActivity.MODE_BEDTIME)
        assertNull("a newer Lock is not held back", heldNewer)
        assertEquals(
            "the newer Lock is returned at once",
            LockActivity.MODE_LOCKED,
            LockSosReturnPolicy.returnModeFor(manualMode = heldNewer ?: LockActivity.MODE_LOCKED, bedtimeEffectiveMode = LockActivity.MODE_BEDTIME),
        )
        // The Lock the wait is about (same identity): held back -> only bedtime if it holds, otherwise nothing.
        val settlingIdentity = LockRebindSettlePolicy.identity(LockActivity.MODE_LOCKED, 5, 7)
        val heldSettling = LockScreenPolicy.heldBackDisplayMode(LockActivity.MODE_LOCKED, settlingIdentity, "5:7", LockState.MODE_NONE)
        assertEquals(LockState.MODE_NONE, heldSettling)
        assertNull(
            "the settling Lock is held back; nothing is returned",
            LockSosReturnPolicy.returnModeFor(manualMode = heldSettling ?: LockActivity.MODE_LOCKED, bedtimeEffectiveMode = LockState.MODE_NONE),
        )
        val heldBedtime = LockScreenPolicy.heldBackDisplayMode(LockActivity.MODE_LOCKED, settlingIdentity, "5:7", LockActivity.MODE_BEDTIME)
        assertEquals("bedtime still holds without the parent's Lock", LockActivity.MODE_BEDTIME, heldBedtime)
        assertEquals(
            LockActivity.MODE_BEDTIME,
            LockSosReturnPolicy.returnModeFor(manualMode = heldBedtime ?: LockActivity.MODE_LOCKED, bedtimeEffectiveMode = heldBedtime ?: LockState.MODE_NONE),
        )
    }

    @Test(timeout = 6_000)
    fun `stored Lock and bedtime running, an Unlock fetched by the settle - both are gone`() = withBg { bg ->
        val answer = CompletableDeferred<Unit>()
        val p = ProcessHarness(bg, pollImpl = { answer.await() })
        LockRebindSettleGate.clock = { p.now.get() }
        p.ruleMode = LockActivity.MODE_BEDTIME
        // The service start: the settle holds the parent's Lock; the gate raises the bedtime page at once.
        assertEquals(SettleAction.START_WAIT, p.serviceStart())
        assertEquals(LockActivity.MODE_BEDTIME, p.page)

        // The settle's answer carries the parent's fresh Unlock: the dispatcher lifts the manual Lock and #1445
        // suppresses tonight's window; the lift path reads the rule mode (none) and raises nothing — both are gone.
        p.ruleMode = LockState.MODE_NONE // #1445 suppression took tonight's window away
        p.page = null // the dispatcher's clearManualOverlay closed the shown page (MODE_UNLOCK)
        p.lock = null
        answer.complete(Unit)
        awaitUntil { p.lifted.get() >= 1 }
        assertNull("the bedtime page is gone and nothing is raised again", p.page)
        assertEquals(0, p.shown.get())

        // Control: the same lift WITHOUT a handled Unlock raises bedtime (it still holds without the parent's Lock).
        LockRebindSettleGate.resetForTest()
        val answer2 = CompletableDeferred<Unit>()
        val q = ProcessHarness(bg, pollImpl = { answer2.await() })
        LockRebindSettleGate.clock = { q.now.get() }
        q.ruleMode = LockActivity.MODE_BEDTIME
        assertEquals(SettleAction.START_WAIT, q.serviceStart())
        assertEquals(LockActivity.MODE_BEDTIME, q.page)
        q.page = null // an unrelated lift dismissed the page before the lift path looked again
        q.lock = null
        answer2.complete(Unit)
        awaitUntil { q.lifted.get() >= 1 }
        assertEquals("without a fresh Unlock, bedtime comes back after the lift", LockActivity.MODE_BEDTIME, q.page)
    }

    @Test(timeout = 8_000)
    fun `page closed during the wait, no answer yet - nothing before the deadline, one Lock at expiry, no second raise on the late confirmation`() = withBg { bg ->
        val late = CompletableDeferred<Unit>()
        val p = ProcessHarness(bg, pollImpl = { late.await() })
        LockRebindSettleGate.clock = { p.now.get() }
        val started = System.nanoTime()
        assertEquals(SettleAction.START_WAIT, p.trigger(SettleTrigger.PROCESS_START))
        // The page decides like the gate at its start: nothing to show during the wait, so it closes.
        assertNull("the page has nothing to show during the wait", p.raiseThroughGate(LockActivity.MODE_LOCKED))
        assertNull(p.page)
        Thread.sleep(300)
        assertEquals("no Lock before the deadline", 0, p.shown.get())
        assertNull(p.page)
        awaitUntil(timeoutMs = 3_000) { p.shown.get() == 1 }
        val shownMs = (System.nanoTime() - started) / 1_000_000
        assertTrue("raised at the deadline, not before it (took $shownMs ms)", shownMs >= 900)
        assertTrue("at the deadline, not waiting for the slow answer (took $shownMs ms)", shownMs < 2_500)
        assertEquals("the stored Lock page is up although the old page is gone", LockActivity.MODE_LOCKED, p.page)
        // The answer arrives late and confirms the Lock still holds: one raise only, nothing lifted.
        late.complete(Unit)
        Thread.sleep(150)
        assertEquals("exactly one Lock raised", 1, p.shown.get())
        assertEquals("a standing Lock is not lifted by a late confirmation", 0, p.lifted.get())
        assertEquals(LockActivity.MODE_LOCKED, p.page)
    }

    @Test(timeout = 8_000)
    fun `SOS return during the wait with no bedtime - nothing at once, one Lock at expiry, no second raise on the late answer`() = withBg { bg ->
        val late = CompletableDeferred<Unit>()
        val p = ProcessHarness(bg, pollImpl = { late.await() })
        LockRebindSettleGate.clock = { p.now.get() }
        val started = System.nanoTime()
        assertEquals(SettleAction.START_WAIT, p.trigger(SettleTrigger.SERVICE_START))
        // Closing SOS returns through the gate: during the wait with no bedtime the SOS return shows nothing.
        assertNull("the SOS return raises nothing during the wait", p.raiseThroughGate(LockActivity.MODE_LOCKED))
        assertNull(p.page)
        awaitUntil(timeoutMs = 3_000) { p.shown.get() == 1 }
        val shownMs = (System.nanoTime() - started) / 1_000_000
        assertTrue("one Lock raised at the deadline (took $shownMs ms)", shownMs >= 900 && shownMs < 2_500)
        assertEquals(LockActivity.MODE_LOCKED, p.page)
        late.complete(Unit)
        Thread.sleep(150)
        assertEquals("no second raise on the late answer", 1, p.shown.get())
        assertEquals(0, p.lifted.get())
    }

    @Test
    fun `the one-second bound, connection, once per minute and newer-lock rules`() {
        assertEquals(1_000L, LockRebindSettlePolicy.WAIT_MS)
        assertEquals(60_000L, LockRebindSettlePolicy.NO_SECOND_WAIT_MS)
        assertTrue(LockRebindSettlePolicy.shouldAsk(LockActivity.MODE_LOCKED, paired = true))
        assertFalse("unpaired: no server to ask", LockRebindSettlePolicy.shouldAsk(LockActivity.MODE_LOCKED, paired = false))
        assertFalse("bedtime is rules, not the parent's lock command", LockRebindSettlePolicy.shouldAsk(LockActivity.MODE_BEDTIME, paired = true))
        assertFalse(LockRebindSettlePolicy.shouldAsk(LockState.MODE_NONE, paired = true))

        // Running clock: the wait is what is left of one second from the start.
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
    fun `wired on rebind - process-owned settle, self-ending gate, every raise path asks it`() {
        val root = listOf(File("src/main/java"), File("app/src/main/java")).first(File::exists)
        val service = root.resolve("com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()
        val onConnected = service.substringAfter("override fun onServiceConnected()").substringBefore("override fun onUnbind(")
        assertTrue("onServiceConnected settles before raising", onConnected.contains("settleStoredLockOnRebind()"))
        assertFalse("no direct raise left in onServiceConnected", onConnected.contains("onUserPresentLockCheck()"))

        val settle = service.substringAfter("private fun settleStoredLockOnRebind()").substringBefore("private fun ruleLockModeWithoutManual()")
        val startAt = settle.indexOf("LockRebindProcessSettle.onServiceStart(this)")
        val gatedAt = settle.indexOf("onUserPresentLockCheck()")
        assertTrue("the service start hands the raise to the process-owned settle", startAt >= 0)
        assertTrue("and always goes through the gated raise afterwards (bedtime at once during the settle)", gatedAt > startAt)
        assertFalse("the start does not return before asking the one gate (Ahmed 8246208754 point 2)", settle.contains("onServiceStart(this)) return"))
        assertFalse("no instance flag any more: one settle for the whole process", service.contains("settlingStoredLock"))
        assertFalse("no per-service settle tokens any more", service.contains("lockSettleTokens"))
        assertTrue("the process settle raises through the bound service", service.contains("internal fun raiseStoredLockNow(): Boolean"))
        assertTrue("and lifts a late-lifted lock through it", service.contains("internal fun dismissLateLiftedNow(): Boolean"))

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

        // The raise paths outside the service: process-start recovery starts the settle (and still asks the one
        // gate otherwise); the boot receiver asks the same gate.
        val recovery = root.resolve("com/familyshield/agent/recovery/ServiceRecovery.kt").readText()
        val recStartAt = recovery.indexOf("LockRebindProcessSettle.onProcessStart(context)")
        val recGateAt = recovery.indexOf("StoredLockRaise.modeToRaiseNow(context)")
        assertTrue("process-start recovery starts the process-owned settle", recStartAt >= 0)
        assertTrue("and always goes through the gated raise afterwards (Ahmed 8246208754 point 2)", recGateAt > recStartAt)
        assertFalse("no early return before the gated raise", recovery.contains("onProcessStart(context)) {"))
        assertFalse("no direct stored-mode raise left in recovery", recovery.contains("showLock(context, LockState.mode(context))"))
        val boot = root.resolve("com/familyshield/agent/receivers/BootReceiver.kt").readText()
        assertTrue("boot receiver asks the one gate", boot.contains("StoredLockRaise.modeToRaiseNow(ctx)"))
        assertFalse("no direct stored-mode raise left at boot", boot.contains("val mode = LockState.mode(ctx)"))
        val bootStartAt = boot.indexOf("LockRebindProcessSettle.onProcessStart(ctx)")
        val bootGateAt = boot.indexOf("StoredLockRaise.modeToRaiseNow(ctx)")
        assertTrue("boot receiver opens the gate before it asks (lead 8253704305 point 1)", bootStartAt >= 0 && bootGateAt > bootStartAt)
        assertTrue(
            "the lock step stands ahead of the web filter so the question is not queued behind it",
            boot.indexOf("guardStep(\"lock screen\")") in 0 until boot.indexOf("guardStep(\"web filter\")"),
        )
        val recoveryTop = recovery.indexOf("LockRebindProcessSettle.onProcessStart(context)")
        val recoveryShowLock = recovery.indexOf("showLock = {")
        assertTrue("recovery asks at the top of run, before the state read and the restarts", recoveryTop in 0 until recoveryShowLock)

        val settleFile = root.resolve("com/familyshield/agent/enforcement/LockRebindSettle.kt").readText()
        assertTrue("one process-wide gate object", settleFile.contains("object LockRebindSettleGate"))
        assertTrue("the gate has a time limit on the running clock", settleFile.contains("expiresAtElapsedMs") && settleFile.contains("clock() < h.expiresAtElapsedMs"))
        assertTrue("the gate takes a new start over", settleFile.contains("fun begin(token: String, holdMs: Long = LockRebindSettlePolicy.WAIT_MS)"))
        assertTrue("one process-owned settle", settleFile.contains("object LockRebindProcessSettle"))
        assertTrue("both starts call it", settleFile.contains("fun onServiceStart(context: Context): Boolean") && settleFile.contains("fun onProcessStart(context: Context): Boolean"))
        assertTrue("once for the process and who owns the gate", settleFile.contains("ranThisProcess") && settleFile.contains("ownerService"))
        assertTrue("a taken-over settle never shows: the new settle owns the raise", settleFile.contains("ownerToken") && settleFile.contains("if (ownerToken == token) showStoredLock()"))
        assertTrue("the coordinator takes a second service start over", settleFile.contains("SettleAction.TAKEOVER_NOW") && settleFile.contains("SettleAction.DEFER"))
        assertTrue("the process settle raises through the bound service or directly", settleFile.contains("AccessibilityMonitorService.raiseStoredLockNow()") && settleFile.contains("showDirect(app, stored)"))
        assertTrue("the process settle lifts a late-lifted lock the same way", settleFile.contains("AccessibilityMonitorService.dismissLateLiftedNow()"))
        assertTrue("outside paths go through the stored-state rule", settleFile.contains("LockRebindSettlePolicy.raiseStoredMode(stored, withoutManual, settling = true)"))
        for (needle in listOf("gate opened waitMs=", "question sent", "answer read ok", "answer read error", "lock raised", "lifted", "gate ended")) {
            assertTrue("the settle logs: $needle", settleFile.contains("\"$needle"))
        }
        assertTrue("and the production log is a fixed-word line with a tag", settleFile.contains("android.util.Log.i(TAG, line)"))
        assertFalse("no age shortcut: #1445 stays the single decision (Codex 8253967797 point 2)",
            settleFile.contains("shouldRaiseRuleLockAfterLift"))
        assertFalse("no pending-Unlock machinery in this change (lead 8254016351 point 3)", settleFile.contains("resolvePendingUnlock"))
        val sos = root.resolve("com/familyshield/agent/sos/SosActivity.kt").readText()
        assertTrue("the SOS return compares identities exactly as the page does (Ahmed 8254373633): a newer Lock is not held back",
            sos.contains("LockRebindSettleGate.currentTargetIdentity()") &&
                sos.contains("LockScreenPolicy.heldBackDisplayMode(") &&
                sos.contains("val manual = heldBack ?: storedManual") &&
                !sos.contains("raiseMode(storedManual, ruleMode, settling)"))
        val bedtimePolicy = root.resolve("com/familyshield/agent/enforcement/BedtimeLockPolicy.kt").readText()
        assertFalse("late rules stay out of this change: no pending Unlock in the store",
            bedtimePolicy.contains("notePendingUnlock") || bedtimePolicy.contains("resolvePendingUnlock"))
        val dispatcher = root.resolve("com/familyshield/agent/commands/CommandDispatcher.kt").readText()
        val unlockFn = dispatcher.substringAfter("private fun unlock(").substringBefore("private fun resume(")
        assertTrue("a handled Unlock decides with #1445 at once (suppressing only the matching window)",
            unlockFn.contains("BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(") &&
                unlockFn.contains("BedtimeLockOverrideStore.suppress(context, windowId)"))
        assertFalse("and keeps nothing for late rules", unlockFn.contains("notePendingUnlock") || unlockFn.contains("clearPendingUnlock"))
        assertTrue("booleans only in the unlock log (no command data)",
            unlockFn.contains("unlock decision rulesReady=\$rulesReady sameWindow=\${windowId != null}"))
        assertTrue("a refused unlock logs the refusal word",
            dispatcher.contains("unlock refused older_than_lock=true"))
        val dismissFn = service.substringAfter("private fun dismissLateLiftedLock()").substringBefore("private fun onUserPresentLockCheck()")
        assertFalse("the service's late lift has no age or pending shortcut",
            dismissFn.contains("shouldRaiseRuleLockAfterLift") || dismissFn.contains("resolvePendingUnlock"))
        assertTrue("it reads the rule mode and raises what still holds", dismissFn.contains("val ruleLock = runCatching { ruleLockModeWithoutManual() }.getOrNull()"))
        val screenPolicy = root.resolve("com/familyshield/agent/enforcement/LockScreenPolicy.kt").readText()
        assertTrue("the display boundary holds back only the lock being settled; a newer Lock wins",
            screenPolicy.contains("fun heldBackDisplayMode(") && !screenPolicy.contains("effectiveModeDuringSettle"))
        assertTrue("the gate names the identity of the lock it is settling",
            settleFile.contains("fun currentTargetIdentity(): String?"))
        val lockActivity = root.resolve("com/familyshield/agent/commands/LockActivity.kt").readText()
        val effectiveFn = lockActivity.substringAfter("private fun currentEffectiveMode()").substringBefore("private val unlinkedReceiver")
        assertTrue("LockActivity keeps the short stored-Lock path unless the Lock is the live settling target (Codex 8254121077)",
            effectiveFn.contains("if (target != null && storedIdentity == target)") &&
                effectiveFn.contains("LockScreenPolicy.heldBackDisplayMode(manual, storedIdentity, target, rule)") &&
                effectiveFn.contains("LockRebindSettleGate.currentTargetIdentity()") &&
                effectiveFn.contains("ruleModeWithoutManualLock("))
        assertTrue("only the target-matching branch needs the rule-only lookup (one lookup on the ordinary screen)",
            effectiveFn.indexOf("ruleModeWithoutManualLock(") > effectiveFn.indexOf("if (target != null && storedIdentity == target)"))
        assertTrue("the visible reason is refreshed on resume when the effective mode changed",
            lockActivity.contains("if (decision.mode != shownMode) applyMode(intent)"))
        assertTrue("the screen logs the fixed reason word it shows",
            lockActivity.contains("android.util.Log.i(\"LockActivity\", \"shown mode=\${decision.mode}\")"))
        val bedtime = root.resolve("com/familyshield/agent/enforcement/BedtimeLockPolicy.kt").readText()
        assertTrue("the rule lock without the parent's lock is computed once", bedtime.contains("fun ruleModeWithoutManualLock("))

        // The stored lock keeps its store time and the server issue time of its Lock command.
        val lockState = root.resolve("com/familyshield/agent/enforcement/LockState.kt").readText()
        assertTrue("issue time is stored with the lock", lockState.contains("putLong(KEY_ISSUED_AT, issuedAtMs)"))
        assertTrue("issue time is cleared with the lock", lockState.contains(".remove(KEY_ISSUED_AT)"))
        assertTrue("issue time can be read", lockState.contains("fun issuedAtMs(context: Context): Long?"))
        assertTrue("store time can be read", lockState.contains("fun sinceMs(context: Context): Long"))
        assertTrue("the dispatcher records the Lock's issue time", dispatcher.contains("issuedAtMs = commandIssuedAtMs(issuedAtIso)"))
        assertTrue("an older Unlock lifts nothing (unlock)", dispatcher.substringAfter("private fun unlock(").substringBefore("private fun resume(").contains("unlockMayLift(issuedAtIso)"))
        assertTrue("an older Resume lifts nothing", dispatcher.substringAfter("private fun resume(").substringBefore("private fun unlockMayLift(").contains("unlockMayLift(issuedAtIso)"))
        assertTrue("the one rule is the policy's", dispatcher.substringAfter("private fun unlockMayLift(").contains("LockRebindSettlePolicy.unlockLifts("))
    }
}
