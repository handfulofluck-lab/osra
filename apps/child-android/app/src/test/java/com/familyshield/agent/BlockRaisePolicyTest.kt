package com.familyshield.agent

import com.familyshield.agent.enforcement.BlockRaise
import com.familyshield.agent.enforcement.BlockRaisePolicy
import com.familyshield.agent.enforcement.PipCoverAction
import com.familyshield.agent.enforcement.PipCoverDecision
import com.familyshield.agent.enforcement.WindowBounds
import com.familyshield.agent.enforcement.WindowLayout
import com.familyshield.agent.security.TamperAlertDedupe
import com.familyshield.agent.security.TamperAlertWorker
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Issue #175 (reopened after #194). Two failures the hardware run showed:
 * - a Meet call screen came back over the block screen, and the retry budget then gave up for good;
 * - a blocked video in picture-in-picture stayed above the block screen, and nobody was told.
 */
class BlockRaisePolicyTest {

    private val meet = "com.google.android.apps.tachyon"
    private val youtube = "com.google.android.youtube"

    @Test
    fun `normal layout - the app that keeps coming back is sent Home and covered every time, a second apart`() {
        val policy = BlockRaisePolicy()
        val raises = (0 until 10).map { i -> policy.decide(meet, WindowLayout.NORMAL, blockedIsActive = true, nowMs = 10_000L + i * 1_000L) }

        assertTrue("never exhausted in the normal layout", raises.all { it.raise && it.goHome })
        assertTrue("never reported as a bypass", raises.none { it.reportBypass })
    }

    @Test
    fun `normal layout - events inside the second do not start another screen`() {
        val policy = BlockRaisePolicy()
        assertTrue(policy.decide(meet, WindowLayout.NORMAL, true, 10_000L).raise)
        assertEquals(BlockRaise.NOTHING, policy.decide(meet, WindowLayout.NORMAL, true, 10_100L))
        assertEquals(BlockRaise.NOTHING, policy.decide(meet, WindowLayout.NORMAL, true, 10_999L))
        assertTrue(policy.decide(meet, WindowLayout.NORMAL, true, 11_000L).raise)
    }

    @Test
    fun `normal layout - a backwards clock does not suppress raises`() {
        val policy = BlockRaisePolicy()
        assertTrue(policy.decide(meet, WindowLayout.NORMAL, true, 10_000L).raise)
        assertTrue(policy.decide(meet, WindowLayout.NORMAL, true, 5_000L).raise)
    }

    @Test
    fun `normal layout - Home is not sent when our own screen is already in front`() {
        val step = BlockRaisePolicy().decide(meet, WindowLayout.NORMAL, blockedIsActive = false, nowMs = 1_000L)
        assertTrue(step.raise)
        assertFalse(step.goHome)
    }

    @Test
    fun `PiP - two raises with Home, then exactly one bypass report for the episode`() {
        val policy = BlockRaisePolicy()
        val steps = (0 until 8).map { i -> policy.decide(youtube, WindowLayout.PICTURE_IN_PICTURE, false, 50_000L + i * 1_000L) }

        assertEquals(2, steps.count { it.raise })
        assertTrue(steps.filter { it.raise }.all { it.goHome })
        assertEquals("one alert per episode, not one per event", 1, steps.count { it.reportBypass })
        assertEquals(50_000L, steps.single { it.reportBypass }.episodeStartMs)
        assertTrue("nothing after the report", steps.drop(3).all { it == BlockRaise.NOTHING })
    }

    @Test
    fun `split screen - two raises, then one bypass report`() {
        val policy = BlockRaisePolicy()
        val steps = (0 until 5).map { i -> policy.decide(youtube, WindowLayout.SPLIT_SCREEN, false, i * 1_000L) }
        assertEquals(2, steps.count { it.raise })
        assertFalse("Home only for PiP or when the blocked app is active", steps.any { it.goHome })
        assertEquals(1, steps.count { it.reportBypass })
    }

    @Test
    fun `a debounced event does not use up one of the two raises`() {
        val policy = BlockRaisePolicy()
        assertTrue(policy.decide(youtube, WindowLayout.PICTURE_IN_PICTURE, false, 0L).raise)
        assertEquals(BlockRaise.NOTHING, policy.decide(youtube, WindowLayout.PICTURE_IN_PICTURE, false, 300L))
        assertTrue(policy.decide(youtube, WindowLayout.PICTURE_IN_PICTURE, false, 1_000L).raise)
        assertTrue(policy.decide(youtube, WindowLayout.PICTURE_IN_PICTURE, false, 2_000L).reportBypass)
    }

    @Test
    fun `the episode ends when no blocked window is seen, so the next PiP starts afresh`() {
        val policy = BlockRaisePolicy()
        repeat(4) { policy.decide(youtube, WindowLayout.PICTURE_IN_PICTURE, false, it * 1_000L) }
        policy.noBlockedWindow()
        // Past the ten-minute alert floor, so the new episode may report too (the floor has its own row).
        val restart = 11 * 60_000L
        val again = (0 until 3).map { policy.decide(youtube, WindowLayout.PICTURE_IN_PICTURE, false, restart + it * 1_000L) }
        assertEquals(2, again.count { it.raise })
        assertEquals(restart, again.single { it.reportBypass }.episodeStartMs)
    }

    @Test
    fun `a PiP window that blinks out and back tells the parent once per ten minutes, not once per episode`() {
        val policy = BlockRaisePolicy()
        fun episode(start: Long) =
            (0 until 3).map { policy.decide(youtube, WindowLayout.PICTURE_IN_PICTURE, false, start + it * 1_000L) }
                .also { policy.noBlockedWindow() }
        assertEquals(1, episode(0L).count { it.reportBypass })
        assertEquals("the raises restart, the alert does not", 2, episode(30_000L).count { it.raise })
        assertEquals(0, episode(60_000L).count { it.reportBypass })
        assertEquals(1, episode(11 * 60_000L).count { it.reportBypass })
    }

    @Test
    fun `leaving PiP for the normal layout is a new episode with no budget`() {
        val policy = BlockRaisePolicy()
        repeat(4) { policy.decide(youtube, WindowLayout.PICTURE_IN_PICTURE, false, it * 1_000L) }
        val normal = policy.decide(youtube, WindowLayout.NORMAL, true, 10_000L)
        assertTrue(normal.raise && normal.goHome)
    }

    @Test
    fun `the PiP cover is added, kept, moved and removed as the window comes and goes`() {
        val corner = WindowBounds(600, 1500, 1000, 1800)
        val dragged = WindowBounds(40, 200, 440, 500)

        assertEquals(PipCoverAction.Keep, PipCoverDecision.decide(blockedPip = null, current = null))
        assertEquals(PipCoverAction.Add(corner), PipCoverDecision.decide(corner, null))
        assertEquals(PipCoverAction.Keep, PipCoverDecision.decide(corner, corner))
        assertEquals(PipCoverAction.Move(dragged), PipCoverDecision.decide(dragged, corner))
        assertEquals(PipCoverAction.Remove, PipCoverDecision.decide(null, dragged))
    }

    @Test
    fun `an empty rectangle is no PiP window to cover`() {
        val empty = WindowBounds(10, 10, 10, 300)
        assertEquals(PipCoverAction.Keep, PipCoverDecision.decide(empty, null))
        assertEquals(PipCoverAction.Remove, PipCoverDecision.decide(empty, WindowBounds(0, 0, 100, 100)))
    }

    @Test
    fun `the bypass alert names the app and layout, once per episode`() {
        val a = TamperAlertDedupe.blockBypassKey("dev-1", youtube, "picture_in_picture", 50_000L)
        assertEquals("dev-1|block_bypass|$youtube|picture_in_picture|50000", a)
        assertNotEquals(a, TamperAlertDedupe.blockBypassKey("dev-1", youtube, "picture_in_picture", 90_000L))
        assertEquals(
            mapOf("type" to "block_bypass", "app" to youtube, "layout" to "split_screen"),
            TamperAlertWorker.metadataFor(TamperAlertWorker.TYPE_BLOCK_BYPASS, youtube, "split_screen"),
        )
        assertEquals(
            mapOf("type" to TamperAlertWorker.TYPE_VPN_REVOKED),
            TamperAlertWorker.metadataFor(TamperAlertWorker.TYPE_VPN_REVOKED, youtube, "split_screen"),
        )
    }

    @Test
    fun `a second app's bypass does not replace the first one's pending work`() {
        val first = TamperAlertWorker.uniqueWorkName(TamperAlertWorker.TYPE_BLOCK_BYPASS, 50_000L, youtube)
        val second = TamperAlertWorker.uniqueWorkName(TamperAlertWorker.TYPE_BLOCK_BYPASS, 50_000L, meet)
        assertNotEquals(first, second)
    }

    // ---- Issue #460: the deferred raise after GLOBAL_ACTION_HOME --------------------------------

    /**
     * On the Flip4 the launch order came out `BlockActivity`, then Home, so the launcher landed on top
     * and the child saw no block screen — 4 of 4 on #452's run and the same on #457's. Both calls are
     * asynchronous and nothing ordered them. The raise now waits for the launcher's own event.
     */
    @Test
    fun `H1 - after Home the raise waits for the launcher`() {
        val policy = BlockRaisePolicy()
        policy.noteHomeSent(youtube, blocked = true, nowMs = 1_000L)

        // Nothing to raise on an event that is not the launcher, however soon it arrives.
        assertEquals(null, policy.launcherFront(launcherFront = false, nowMs = 1_100L))
        // Mutant: raise on the pending flag instead of on the launcher, and this row goes red.
        val raised = policy.launcherFront(launcherFront = true, nowMs = 1_120L)
        assertEquals(BlockRaisePolicy.PendingRaise(youtube, blocked = true, sinceMs = 1_000L), raised)
    }

    @Test
    fun `H2 - no launcher event still raises at the fallback`() {
        val policy = BlockRaisePolicy()
        policy.noteHomeSent(youtube, blocked = false, nowMs = 1_000L)

        assertEquals("one millisecond short of the fallback is still a wait", null,
            policy.launcherFront(launcherFront = false, nowMs = 1_000L + BlockRaisePolicy.DEFAULT_HOME_FALLBACK_MS - 1))
        // Mutant: drop the fallback and a launcher that reports nothing leaves the app blocked forever.
        val raised = policy.launcherFront(launcherFront = false, nowMs = 1_000L + BlockRaisePolicy.DEFAULT_HOME_FALLBACK_MS)
        assertEquals(BlockRaisePolicy.PendingRaise(youtube, blocked = false, sinceMs = 1_000L), raised)
    }

    @Test
    fun `H3 - a launcher event raises once, not on every event`() {
        val policy = BlockRaisePolicy()
        policy.noteHomeSent(youtube, blocked = true, nowMs = 1_000L)
        assertNotEquals(null, policy.launcherFront(launcherFront = true, nowMs = 1_010L))

        // Mutant: keep the pending raise after it fires and every launcher event re-raises the screen.
        assertEquals(null, policy.launcherFront(launcherFront = true, nowMs = 1_500L))
        assertEquals(null, policy.launcherFront(launcherFront = true, nowMs = 9_000L))
        assertEquals(null, policy.pendingRaise())
    }

    @Test
    fun `H4 - without Home the raise is immediate, as before`() {        // The issue named the PiP case here, but PiP does send Home by #175's design ("each sending Home
        // first in PiP"), so deferral applies there too. The case that really has no Home is a blocked
        // window that is NOT the active one in the normal layout — the other split pane — and there the
        // service raises straight away because nothing is deferred.
        val policy = BlockRaisePolicy()
        val step = policy.decide(youtube, WindowLayout.NORMAL, blockedIsActive = false, nowMs = 1_000L)

        assertTrue(step.raise)
        assertFalse("no Home in this case, so nothing is deferred", step.goHome)
        assertEquals("and no pending raise is created", null, policy.pendingRaise())
    }

    /**
     * Issue #460 review, H5: a cleared raise never fires.
     *
     * `cancelDeferredRaise()` is what stops a posted fallback from raising after consent was withdrawn
     * (ADR-0008 §3: a paused agent enforces nothing) or after the service was destroyed. Without the
     * row, `clearPendingRaise()` could become a no-op and both cases would silently regress.
     */
    @Test
    fun `H5 - a cleared raise never fires`() {
        val policy = BlockRaisePolicy()
        policy.noteHomeSent(youtube, blocked = true, nowMs = 1_000L)
        policy.clearPendingRaise()

        assertEquals("no launcher will raise it", null, policy.launcherFront(launcherFront = true, nowMs = 1_100L))
        // Mutant: make `clearPendingRaise` a no-op and the fallback raises a screen nobody allowed.
        assertEquals("and neither will the fallback", null,
            policy.launcherFront(launcherFront = false, nowMs = 1_000L + 10 * BlockRaisePolicy.DEFAULT_HOME_FALLBACK_MS))
        assertEquals(null, policy.pendingRaise())
    }

    /**
     * #741 AB01 (hosted emulator, 13 Dec; Antigravity's trace, board 7677951354). The block screen started
     * before our Home had landed and Home buried it behind the launcher. The fallback now waits, in
     * bounded ticks, while the blocked app still has a full-screen window.
     */
    @Test
    fun `H6 - the fallback waits while the blocked app is still on screen, then raises once it has left`() {
        val policy = BlockRaisePolicy()
        policy.noteHomeSent(youtube, blocked = true, nowMs = 1_000L)

        // Mutant A: ignore pendingPkgStillVisible and raise at the first tick, before Home has landed.
        assertEquals(BlockRaisePolicy.FallbackStep.Wait, policy.fallbackTick(pendingPkgStillVisible = true))
        assertEquals(BlockRaisePolicy.FallbackStep.Wait, policy.fallbackTick(pendingPkgStillVisible = true))
        val raised = policy.fallbackTick(pendingPkgStillVisible = false)
        assertEquals(BlockRaisePolicy.FallbackStep.Raise(BlockRaisePolicy.PendingRaise(youtube, blocked = true, sinceMs = 1_000L)), raised)
        assertEquals("raised once, not again", BlockRaisePolicy.FallbackStep.Idle, policy.fallbackTick(pendingPkgStillVisible = false))
        assertEquals(null, policy.pendingRaise())
    }

    @Test
    fun `H7 - a Home that never lands still raises after the bounded wait`() {
        val policy = BlockRaisePolicy()
        policy.noteHomeSent(youtube, blocked = false, nowMs = 1_000L)
        repeat(BlockRaisePolicy.MAX_FALLBACK_WAITS) {
            assertEquals(BlockRaisePolicy.FallbackStep.Wait, policy.fallbackTick(pendingPkgStillVisible = true))
        }
        // Mutant B: no bound, and an app Home cannot move (a stuck launcher) stays unblocked forever.
        val raised = policy.fallbackTick(pendingPkgStillVisible = true)
        assertTrue(raised is BlockRaisePolicy.FallbackStep.Raise)
        assertTrue("the whole wait stays under two seconds past the first fallback",
            BlockRaisePolicy.MAX_FALLBACK_WAITS * BlockRaisePolicy.HOME_RECHECK_MS <= 2_000L)
    }

    @Test
    fun `H8 - a new Home or a cleared raise starts the wait budget afresh`() {
        val policy = BlockRaisePolicy()
        policy.noteHomeSent(youtube, blocked = true, nowMs = 1_000L)
        repeat(BlockRaisePolicy.MAX_FALLBACK_WAITS) { policy.fallbackTick(pendingPkgStillVisible = true) }
        // Mutant C: keep the spent budget, and the next episode raises before its own Home lands.
        policy.noteHomeSent(meet, blocked = true, nowMs = 5_000L)
        assertEquals(BlockRaisePolicy.FallbackStep.Wait, policy.fallbackTick(pendingPkgStillVisible = true))
        policy.clearPendingRaise()
        assertEquals(BlockRaisePolicy.FallbackStep.Idle, policy.fallbackTick(pendingPkgStillVisible = false))
    }

    @Test
    fun `H9 - the service never advances a raise in the event that sent Home, nor on a stale launcher event`() {
        val source = serviceSource()
        // Mutant D: advance right after noteHomeSent in the same event (the original AB01 race).
        assertTrue(source.contains("val homeSentNow = enforceVisibleBlocks(snapshot, foreground)"))
        assertTrue(source.contains("if (!homeSentNow) advanceDeferredRaise(foreground, snapshot)"))
        // Mutant E: fall back to the event's package, so a queued launcher event counts as Home landed.
        assertFalse(source.contains("advanceDeferredRaise(foreground ?: eventPkg)"))
        // Mutant F: raise on a launcher event while the blocked app still has a full-screen window.
        assertTrue(source.contains("if (fullScreenWindowOf(snapshot, pendingPkg)) return"))
        assertTrue(source.contains("when (val step = blockRaisePolicy.fallbackTick(pendingPkgStillVisible = stillVisible))"))
        assertTrue(source.contains("main.postDelayed(deferredRaise, BlockRaisePolicy.HOME_RECHECK_MS)"))
    }

    // ---- #741 AB01/AB05: our second Home buried the block screen (Ahmed's ruling, 23 Dec 2026) ----------

    /** Mutant: drop the pending check from `decide`, and a second Home goes out while the raise still waits. */
    @Test
    fun `A1 - no second Home while a raise is pending, whichever blocked app asks`() {
        val policy = BlockRaisePolicy()
        assertTrue(policy.decide(meet, WindowLayout.NORMAL, true, 10_000L).goHome)
        policy.noteHomeSent(meet, blocked = true, nowMs = 10_000L)

        assertEquals(BlockRaise.NOTHING, policy.decide(meet, WindowLayout.NORMAL, true, 11_500L))
        assertEquals(BlockRaise.NOTHING, policy.decide(youtube, WindowLayout.NORMAL, true, 11_500L))
    }

    /** Mutant: make `noteRaised` a no-op, and the second counts from the decision, as in the five failures. */
    @Test
    fun `A2 - the second counts from the real raise, not from the decision`() {
        val policy = BlockRaisePolicy()
        policy.decide(youtube, WindowLayout.NORMAL, true, 10_000L)
        policy.noteHomeSent(youtube, blocked = true, nowMs = 10_000L)
        assertNotEquals(null, policy.launcherFront(launcherFront = true, nowMs = 10_800L))
        policy.noteRaised(youtube, nowMs = 10_800L)

        assertEquals(BlockRaise.NOTHING, policy.decide(youtube, WindowLayout.NORMAL, true, 11_799L))
        assertTrue(policy.decide(youtube, WindowLayout.NORMAL, true, 11_800L).goHome)
    }

    /** Mutants: a longer wait, or events that restart it, and a blocked app stays open past the hard end. */
    @Test
    fun `A3 - a pending raise ends after two seconds however many events arrive`() {
        assertEquals(2_000L, BlockRaisePolicy.MAX_PENDING_MS)
        val policy = BlockRaisePolicy()
        policy.decide(meet, WindowLayout.NORMAL, true, 0L)
        policy.noteHomeSent(meet, blocked = true, nowMs = 0L)
        var now = BlockRaisePolicy.DEFAULT_HOME_FALLBACK_MS
        while (policy.fallbackTick(pendingPkgStillVisible = true) == BlockRaisePolicy.FallbackStep.Wait) {
            repeat(5) { assertEquals(BlockRaise.NOTHING, policy.decide(meet, WindowLayout.NORMAL, true, now + it * 40L)) }
            assertEquals("the wait still counts from the first Home", 0L, policy.pendingRaise()?.sinceMs)
            now += BlockRaisePolicy.HOME_RECHECK_MS
        }
        assertEquals(2_000L, now)
        assertEquals(null, policy.pendingRaise())
    }

    /** The accepted cost (#175, the Meet case): about three seconds between two Homes at most, not longer. */
    @Test
    fun `A4 - Meet coming straight back is sent Home again within three seconds`() {
        val policy = BlockRaisePolicy()
        assertTrue(policy.decide(meet, WindowLayout.NORMAL, true, 0L).goHome)
        policy.noteHomeSent(meet, blocked = true, nowMs = 0L)
        repeat(BlockRaisePolicy.MAX_FALLBACK_WAITS) { policy.fallbackTick(pendingPkgStillVisible = true) }
        assertTrue(policy.fallbackTick(pendingPkgStillVisible = true) is BlockRaisePolicy.FallbackStep.Raise)
        policy.noteRaised(meet, nowMs = BlockRaisePolicy.MAX_PENDING_MS)

        assertTrue(policy.decide(meet, WindowLayout.NORMAL, true, 3_000L).goHome)
    }

    /** Mutant: apply the pending check to every layout, and PiP loses its second raise and its report. */
    @Test
    fun `A5 - picture-in-picture and split screen keep their own spacing while a raise is pending`() {
        for (layout in listOf(WindowLayout.PICTURE_IN_PICTURE, WindowLayout.SPLIT_SCREEN)) {
            val policy = BlockRaisePolicy()
            assertTrue(policy.decide(youtube, layout, true, 0L).goHome)
            policy.noteHomeSent(youtube, blocked = true, nowMs = 0L, layout = layout)
            assertTrue(policy.decide(youtube, layout, true, 1_000L).goHome)
            assertTrue(policy.decide(youtube, layout, true, 2_000L).reportBypass)
        }
    }

    /** Mutants: keep the first app's name; or restart the wait, and switching apps keeps the screen away. */
    @Test
    fun `A6 - another blocked app opened during the wait is the one the screen names, within the same wait`() {
        val policy = BlockRaisePolicy()
        policy.decide(meet, WindowLayout.NORMAL, true, 0L)
        policy.noteHomeSent(meet, blocked = true, nowMs = 0L)
        repeat(4) { policy.fallbackTick(pendingPkgStillVisible = true) }

        assertEquals(BlockRaise.NOTHING, policy.decide(youtube, WindowLayout.NORMAL, true, 1_500L))
        assertEquals(meet, policy.retargetPending(youtube, blocked = false))
        assertEquals("the same app again changes nothing", null, policy.retargetPending(youtube, blocked = false))
        assertEquals(BlockRaisePolicy.PendingRaise(youtube, blocked = false, sinceMs = 0L), policy.pendingRaise())

        repeat(BlockRaisePolicy.MAX_FALLBACK_WAITS - 4) {
            assertEquals(BlockRaisePolicy.FallbackStep.Wait, policy.fallbackTick(pendingPkgStillVisible = true))
        }
        val raised = policy.fallbackTick(pendingPkgStillVisible = true) as BlockRaisePolicy.FallbackStep.Raise
        assertEquals(youtube, raised.raise.pkg)
        assertEquals("nothing pending, nothing to rename", null, policy.retargetPending(meet, blocked = true))
        assertTrue(serviceSource().contains("blockRaisePolicy.retargetPending(pkg, decision == RuleRepository.Decision.BLOCK, verdict.reason)"))
    }

    /**
     * The timer that ends the wait was lost: no tick at all. Mutants: hold for as long as a raise is pending,
     * and a blocked app stays open for good; or age the wait by the wall clock, and setting it back does the same.
     */
    @Test
    fun `A7 - a pending raise whose ticks never come stops holding back Home by itself`() {
        assertEquals(2_500L, BlockRaisePolicy.PENDING_HOLD_MS)
        fun waiting() = BlockRaisePolicy().also {
            it.decide(meet, WindowLayout.NORMAL, true, nowMs = 50_000L, elapsedMs = 1_000L)
            it.noteHomeSent(meet, blocked = true, nowMs = 50_000L, elapsedMs = 1_000L)
        }
        assertEquals(BlockRaise.NOTHING, waiting().decide(meet, WindowLayout.NORMAL, true, 52_500L, elapsedMs = 3_500L))
        assertTrue(waiting().decide(meet, WindowLayout.NORMAL, true, 52_501L, elapsedMs = 3_501L).goHome)
        // The clock was set back: by an hour, and by just enough to look like half a second.
        assertTrue(waiting().decide(meet, WindowLayout.NORMAL, true, 50_000L - 3_600_000L, elapsedMs = 3_501L).goHome)
        assertTrue(waiting().decide(meet, WindowLayout.NORMAL, true, 50_500L, elapsedMs = 3_501L).goHome)
        assertTrue(serviceSource().contains("elapsedMs = SystemClock.elapsedRealtime(),"))
    }

    private fun serviceSource(): String {
        val relative = "apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt"
        var dir: java.io.File? = java.io.File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = java.io.File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("not found from ${System.getProperty("user.dir")}: $relative")
    }
}
