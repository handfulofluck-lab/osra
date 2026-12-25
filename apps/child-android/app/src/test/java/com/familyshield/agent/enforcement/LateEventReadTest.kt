package com.familyshield.agent.enforcement

import com.familyshield.agent.data.RuleRepository.Decision
import com.familyshield.agent.data.Verdict
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** #741 AB01: a late event for the app we have just raised over must not send Home again (Ahmed, 23 Dec 2026). */
class LateEventReadTest {
    private val game = "com.example.game"
    private val video = "com.example.video"
    private val own = "com.osratech.child"
    private val home = "com.example.launcher"
    private val nothingNamed = WindowSnapshot(null, emptyList())

    /** [game] was blocked, sent Home and covered; its block screen was raised at 10 s. */
    private fun raisedAtTen() = BlockRaisePolicy().also {
        assertTrue(it.decide(game, WindowLayout.NORMAL, true, 9_500L).goHome)
        it.noteHomeSent(game, blocked = true, nowMs = 9_500L)
        assertTrue(it.launcherFront(launcherFront = true, nowMs = 10_000L) != null)
        it.noteRaised(game, nowMs = 10_000L)
    }

    private fun event(policy: BlockRaisePolicy, atMs: Long, pkg: String = game, snapshot: WindowSnapshot = nothingNamed, again: Boolean = false) =
        VisibleBlockStep.decide(
            snapshot, active = pkg, evaluate = { Verdict(if (it == game || it == video) Decision.BLOCK else Decision.ALLOW) },
            isEssential = { it == home || it == own }, policy = policy, nowMs = atMs, windowsReadAgain = again,
        )?.step

    /** Attempt 39 of run 51357552701: 1,150 ms after the raise. Mutant: drop the hold, and this is a Home. */
    @Test
    fun `a late event just after our raise sends no Home, the windows are read again`() {
        assertEquals(BlockRaise.READ_AGAIN, event(raisedAtTen(), 11_150L))
        assertFalse(BlockRaise.READ_AGAIN.goHome || BlockRaise.READ_AGAIN.raise)
    }

    /** Mutant: hold every event-only Home, and a blocked app opened for the first time stays up. */
    @Test
    fun `the first opening named by an event only is sent Home at once`() {
        assertTrue(event(BlockRaisePolicy(), 10_000L)!!.goHome)
    }

    @Test
    fun `an app a window names is never held back`() {
        val visible = VisibleWindow(game, inPictureInPicture = false, bounds = null)
        assertTrue(event(raisedAtTen(), 11_150L, snapshot = WindowSnapshot(game, emptyList()))!!.goHome)
        assertTrue(event(raisedAtTen(), 11_150L, snapshot = WindowSnapshot(null, listOf(visible)))!!.goHome)
    }

    /** Mutant: compare no package, and opening a second blocked app gains a second. */
    @Test
    fun `another blocked app gets its Home at once`() {
        assertTrue(event(raisedAtTen(), 11_150L, pkg = video)!!.goHome)
    }

    /** Mutant: let an event restart the count, and a child who keeps tapping keeps the app open. */
    @Test
    fun `repeated openings cannot stretch it, the count is from the raise`() {
        assertEquals(2_500L, BlockRaisePolicy.EVENT_ONLY_HOLD_MS)
        val policy = raisedAtTen()
        for (at in 11_000L..12_500L step 100L) assertEquals("at $at", BlockRaise.READ_AGAIN, event(policy, at))
        assertTrue(event(policy, 12_501L)!!.goHome)
    }

    @Test
    fun `after the last read the event is believed and Home goes out`() {
        assertTrue(event(raisedAtTen(), 12_000L, again = true)!!.goHome)
    }

    /** Mutant: count the hold with the wall clock, and setting the clock back holds Home for hours. */
    @Test
    fun `the hold is aged by the monotonic clock`() {
        val policy = BlockRaisePolicy()
        policy.noteRaised(game, nowMs = 3_600_000L, elapsedMs = 10_000L)
        assertTrue(policy.decide(game, WindowLayout.NORMAL, true, nowMs = 1_000L, elapsedMs = 12_501L, eventOnly = true).goHome)
        assertTrue(policy.decide(game, WindowLayout.PICTURE_IN_PICTURE, true, nowMs = 9_000L, elapsedMs = 11_000L, eventOnly = true).goHome)
    }

    @Test
    fun `every read ends in a decision, at the latest the fourth, one second after the event`() {
        fun read(snapshot: WindowSnapshot, reads: Int = 1) = LateEventRead.decide(snapshot, game, own, setOf(home), reads)
        val behind = VisibleWindow(game, inPictureInPicture = false, bounds = null)
        assertEquals(LateEventRead.Result.NAMED, read(WindowSnapshot(game, emptyList())))
        assertEquals(LateEventRead.Result.NAMED, read(WindowSnapshot(null, listOf(behind))))
        assertEquals(LateEventRead.Result.NAMED, read(WindowSnapshot(own, listOf(behind))))
        assertEquals(LateEventRead.Result.OWN, read(WindowSnapshot(own, emptyList())))
        assertEquals(LateEventRead.Result.LAUNCHER, read(WindowSnapshot(home, emptyList())))
        assertEquals(LateEventRead.Result.OTHER, read(WindowSnapshot(video, emptyList())))
        for (n in 1..3) assertEquals(LateEventRead.Result.READ_AGAIN, read(nothingNamed, n))
        assertEquals(LateEventRead.Result.UNREADABLE, read(nothingNamed, 4))
        assertEquals(1_000L, LateEventRead.MAX_READS * LateEventRead.READ_EVERY_MS)
    }

    // ---- wiring: the service must do what the rules above say -----------------------------------------

    private val service = source("services/AccessibilityMonitorService.kt")
    private fun body(start: String) = service.substringAfter(start).substringBefore("\n    }")

    @Test
    fun `the service reads afresh, never restarts a running wait, and logs every end`() {
        val start = body("private fun startLateEventReads(pkg: String) {")
        assertTrue(start.trimStart().startsWith("if (lateEvent?.pkg == pkg) return"))
        val read = body("private fun readLateEventAgain() {")
        assertTrue(read.indexOf("clearCache()") in 0 until read.indexOf("val snapshot = windowSnapshot()"))
        assertTrue(read.contains("SosActivity.isShowing") && read.contains("consentState.isPaused()"))
        assertTrue(read.contains("endLateEventReads(result.word)"))
        assertTrue(read.contains("enforceVisibleBlocks(snapshot, snapshot.activePackage ?: late.pkg, windowsReadAgain = true)"))
        assertEquals("the wait is cleared in one place, which logs", 1, Regex("lateEvent = null\\n").findAll(service).count())
        assertTrue(body("private fun endLateEventReads(why: String) {").contains("hold end=\$why"))
        assertTrue("consent, SOS and the service stopping", body("private fun cancelDeferredRaise() {").contains("endLateEventReads(\"cancelled\")"))
        assertTrue(service.contains("blockRaisePolicy.noteRaised(raise.pkg, System.currentTimeMillis(), SystemClock.elapsedRealtime())"))
    }

    /** The stand-in for "Android names no window" is for the emulator test; nothing in the app may set it. */
    @Test
    fun `the app never replaces its own window list`() {
        assertEquals(2, Regex("snapshotForTest").findAll(service).count())
        assertNull(Regex("snapshotForTest = [^n]").find(service))
    }

    private fun source(name: String): String {
        val relative = "apps/child-android/app/src/main/java/com/familyshield/agent/$name"
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText().replace("\r\n", "\n")
            dir = dir.parentFile
        }
        throw AssertionError("not found: $relative")
    }
}
