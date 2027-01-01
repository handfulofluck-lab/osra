package com.familyshield.agent.enforcement

import com.familyshield.agent.sos.SosOpening
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #741 AB01/AB05: the one extra raise after our own Home buried the block screen, under every condition of
 * Ahmed's ruling of 23 Dec 2026. The first half is the decision; the second pins the wiring, because the
 * service and the activity cannot be started here.
 *
 * Mutants: drop any one condition from `shouldRaiseAgain` and the row that names it goes red.
 */
class BlockRaiseCheckPolicyTest {

    /** The five captured failures: the launcher in front, no screen of ours, the app still blocked. */
    private val lost = BlockRaiseCheck(
        raisedAtMs = 10_000L,
        nowMs = 11_200L,
        launcherInFront = true,
        ownWindowShowing = false,
        stillBlocked = true,
        consentPaused = false,
        paired = true,
        setupComplete = true,
        childLeftAtMs = 0L,
        screenOn = true,
        keyguardLocked = false,
        sosShowing = false,
        inCall = false,
        locked = false,
        ringing = false,
        askParentShowing = false,
        parentPinShowing = false,
        filterRecoveryNeeded = false,
        permissionPromptShowing = false,
    )

    private fun raises(check: BlockRaiseCheck) = BlockRaiseCheckPolicy.shouldRaiseAgain(check)

    @Test
    fun `a block screen buried by our own Home is raised again`() = assertTrue(raises(lost))

    @Test
    fun `nothing is raised when the screen is there or another app is in front`() {
        assertFalse("launcher not in front", raises(lost.copy(launcherInFront = false)))
        assertFalse("a screen of ours is showing", raises(lost.copy(ownWindowShowing = true)))
    }

    @Test
    fun `nothing is raised when the rules no longer ask for it`() {
        assertFalse("allowed by now", raises(lost.copy(stillBlocked = false)))
        assertFalse("consent paused", raises(lost.copy(consentPaused = true)))
        assertFalse("not paired", raises(lost.copy(paired = false)))
        assertFalse("setup not complete", raises(lost.copy(setupComplete = false)))
    }

    @Test
    fun `each exception stops the extra raise on its own`() {
        val exceptions = mapOf(
            "screen off" to lost.copy(screenOn = false),
            "keyguard" to lost.copy(keyguardLocked = true),
            "SOS" to lost.copy(sosShowing = true),
            "call" to lost.copy(inCall = true),
            "Lock" to lost.copy(locked = true),
            "Ring" to lost.copy(ringing = true),
            "ask a parent" to lost.copy(askParentShowing = true),
            "parent PIN" to lost.copy(parentPinShowing = true),
            "filter recovery" to lost.copy(filterRecoveryNeeded = true),
            "permission prompt" to lost.copy(permissionPromptShowing = true),
        )
        assertEquals(emptyList<String>(), exceptions.filterValues(::raises).keys.toList())
    }

    @Test
    fun `a child who left by the exit or Back is not brought back, an older exit does not count`() {
        assertFalse(raises(lost.copy(childLeftAtMs = 10_000L)))
        assertFalse(raises(lost.copy(childLeftAtMs = 10_600L)))
        assertTrue(raises(lost.copy(childLeftAtMs = 9_999L)))
    }

    @Test
    fun `the check belongs to its raise, a late one does nothing`() {
        assertTrue(BlockRaiseCheckPolicy.CHECK_DELAY_MS < BlockRaiseCheckPolicy.CHECK_WINDOW_MS)
        assertEquals(2_500L, BlockRaiseCheckPolicy.CHECK_WINDOW_MS)
        assertTrue(raises(lost.copy(nowMs = 12_500L)))
        assertFalse(raises(lost.copy(nowMs = 12_501L)))
        assertFalse("a clock before the raise", raises(lost.copy(nowMs = 9_999L)))
    }

    @Test
    fun `Android's permission prompt is recognised on every version`() {
        for (pkg in listOf(
            "com.android.permissioncontroller",
            "com.google.android.permissioncontroller",
            "com.google.android.packageinstaller",
        )) assertTrue(pkg, BlockRaiseCheckPolicy.isPermissionPrompt(pkg))
        assertFalse(BlockRaiseCheckPolicy.isPermissionPrompt("com.google.android.apps.nexuslauncher"))
        assertFalse(BlockRaiseCheckPolicy.isPermissionPrompt(null))
    }

    /** Mutants: count every start (two attempts for one), or never count a repeat (none if the first was lost). */
    @Test
    fun `one raise is one attempt, whichever of its starts arrives`() {
        val once = BlockAttemptOnce()
        assertTrue("the first start, or the repeat when the first never ran", once.firstTime("a"))
        assertFalse("the repeat", once.firstTime("a"))
        assertTrue("the child's next attempt", once.firstTime("b"))
        assertTrue("no id counts, as before", once.firstTime(null))
        assertTrue(once.firstTime(null))
    }

    /** Mutant: ask only whether SOS is visible, and the block screen comes up over an SOS that is just opening. */
    @Test
    fun `SOS tapped and its screen not up yet, and the block screen stays away`() {
        val sos = SosOpening()
        sos.asked(lost.raisedAtMs + 1_000L)
        assertFalse(raises(lost.copy(sosShowing = sos.isOpening(lost.nowMs))))
        assertTrue("without the tap it is raised", raises(lost.copy(sosShowing = SosOpening().isOpening(lost.nowMs))))
    }

    // ---- wiring -------------------------------------------------------------------------------------

    private val service = source("services/AccessibilityMonitorService.kt")
    private val deferred = service.substringAfter("private fun raiseDeferred(").substringBefore("\n    }")
    private val check = service.substringAfter("private fun raiseAgainIfLost()").substringBefore("\n    }")

    @Test
    fun `only a raise that followed our Home, in the normal layout, is spaced and checked`() {
        val normalOnly = deferred.indexOf("if (raise.layout != WindowLayout.NORMAL) return")
        assertTrue(normalOnly >= 0)
        assertTrue(deferred.indexOf("blockRaisePolicy.noteRaised(raise.pkg") > normalOnly)
        assertTrue(deferred.indexOf("main.postDelayed(raiseCheck, BlockRaiseCheckPolicy.CHECK_DELAY_MS)") > normalOnly)
        assertEquals("both deferred paths, nothing else", 2, Regex("""\braiseDeferred\((deferred|step\.raise)\)""").findAll(service).count())
        assertTrue("PiP and split keep their layout", service.contains("verdict.reason, layout, SystemClock.elapsedRealtime())"))
    }

    @Test
    fun `the check runs once, sends no Home and cannot start another check`() {
        assertTrue(check.contains("raiseToCheck = null"))
        assertTrue(check.contains("if (!BlockRaiseCheckPolicy.shouldRaiseAgain(check)) return"))
        assertFalse(check.contains("performGlobalAction"))
        assertFalse(check.contains("postDelayed"))
        assertFalse(check.contains("raiseDeferred"))
        val cancel = service.substringAfter("private fun cancelDeferredRaise()").substringBefore("\n    }")
        assertTrue("consent, SOS and the service stopping drop the check too", cancel.contains("cancelRaiseCheck()"))
    }

    /**
     * Mutant: drop the raise whenever an emergency screen counts as open. Between our Home and the home screen Android
     * can name no window, and during a countdown the blocked app was then gone without its block screen.
     */
    @Test
    fun `a countdown the child has left holds the raise, and SOS or a dialer drops it`() {
        val hold = service.substringAfter("private fun holdOrDropRaise()").substringBefore("\n    }")
        val left = hold.indexOf("!SosActivity.canBeLeftForAnotherApp")
        val drop = hold.indexOf("cancelDeferredRaise()")
        assertTrue(left in 0 until drop)
        assertTrue(hold.indexOf("dialerOpening.remainingMs(") in left until drop)
        assertTrue("looked at again", hold.indexOf("main.postDelayed(deferredRaise, BlockRaisePolicy.HOME_RECHECK_MS)") > drop)
        assertEquals("two ways to a raise, and two in the search for blocked apps", 4, Regex("""\bholdOrDropRaise\(\)\n""").findAll(service.replace("private fun holdOrDropRaise()", "")).count())
        assertTrue("the check still knows its raise while it reads the screen", check.indexOf("sosShowing = emergencyScreenOpen()") < check.indexOf("raiseToCheck = null"))
    }

    /** Mutant: feed a constant for any of these, and the exception exists only on paper. */
    @Test
    fun `every condition is read fresh from its own source`() {
        for (read in listOf(
            "val snapshot = windowSnapshot()",
            "val verdict = rules.verdict(pkg)",
            "consentPaused = consentState.isPaused()",
            "paired = settings.isManagedWhenAlreadyActiveSync()",
            "setupComplete = !requiredGrantsIncompleteForPairedDevice()",
            "childLeftAtMs = BlockScreenExit.leftAtMs",
            "?.isInteractive == true",
            "?.isKeyguardLocked == true",
            "sosShowing = emergencyScreenOpen()",
            "inCall = calls.isRinging() || shadeAudioModeNormal() != true",
            "locked = LockActivity.isShowing || LockState.isActive(this) || isEffectiveLockActive()",
            "ringing = Ringer.isRinging",
            "askParentShowing = AskParentActivity.isShowing",
            "parentPinShowing = GuardGateState.showing",
            "filterRecoveryNeeded = VpnState.isFilterLost(this, settings, consentState)",
            "BlockRaiseCheckPolicy.isPermissionPrompt(snapshot.activePackage)",
        )) assertTrue(read, check.contains(read))
    }

    @Test
    fun `the exit is recorded, and the repeat carries the id of its raise into the count`() {
        val block = source("enforcement/BlockActivity.kt")
        val goHome = block.substringAfter("private fun goHome()").substringBefore("\n    }")
        assertTrue(goHome.contains("BlockScreenExit.leftAtMs = android.os.SystemClock.elapsedRealtime()"))
        assertTrue("Back leaves the same way", block.substringAfter("override fun handleOnBackPressed()").trimStart(' ', '{', '\r', '\n').startsWith("goHome()"))

        val report = block.substringAfter("private fun reportBlockedAttempt(").substringBefore("private fun requestAccess(")
        val once = report.indexOf("if (!attemptOnce.firstTime(intent.getStringExtra(EXTRA_RAISE_ID))) return")
        assertTrue(once >= 0 && report.indexOf("AttemptCounter.next(") > once)

        val blocker = source("enforcement/AppBlocker.kt")
        val again = blocker.substringAfter("fun raiseAgain(").substringBefore("\n    }")
        assertTrue(again.contains("lastRaise?.takeIf { it.first == pkg }?.second"))
        assertTrue(again.contains("show(pkg, BlockActivity.REASON_BLOCKED, window, raiseId)"))
        assertTrue(blocker.contains(".putExtra(BlockActivity.EXTRA_RAISE_ID, raiseId)"))

        val ask = source("ui/request/AskParentActivity.kt")
        assertTrue(ask.contains("visible.started()") && ask.contains("visible.stopped()"))
    }

    private fun source(name: String): String {
        val relative = "apps/child-android/app/src/main/java/com/familyshield/agent/$name"
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText().replace("\r\n", "\n")
            dir = dir.parentFile
        }
        throw AssertionError("not found from ${System.getProperty("user.dir")}: $relative")
    }
}
