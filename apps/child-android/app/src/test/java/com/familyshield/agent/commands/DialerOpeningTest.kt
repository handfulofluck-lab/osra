package com.familyshield.agent.commands

import com.familyshield.agent.enforcement.LockEnforcementPolicy
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.enforcement.VisibleWindow
import com.familyshield.agent.enforcement.WindowSnapshot
import com.familyshield.agent.recovery.LockRecoveryPolicy
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Lock waits for a dialer that was opened from it, and only for that. */
class DialerOpeningTest {
    private val facts = object : PackageFacts {
        override fun isSystemApp(pkg: String) = pkg != GAME
        override fun dialerRoleHolders() = setOf(DIALER)
        override fun homePackages() = setOf(HOME)
    }

    private fun waits(active: String?, vararg windows: String) = LockEnforcementPolicy.mayWaitForDialer(
        WindowSnapshot(active, windows.map { VisibleWindow(it, inPictureInPicture = false) }), OWN, facts,
    )

    @Test
    fun `the wait starts with the tap and ends by itself`() {
        val opening = DialerOpening()
        assertEquals("no tap, no wait", 0L, opening.remainingMs(1_000L))
        opening.tapped(1_000L, 1_000L)
        assertEquals(DialerOpening.LIMIT_MS, opening.remainingMs(1_000L))
        assertEquals("asking does not make it longer", 1L, opening.remainingMs(1_000L + DialerOpening.LIMIT_MS - 1L))
        assertEquals(0L, opening.remainingMs(1_000L + DialerOpening.LIMIT_MS))
        assertEquals("a clock that went back holds nothing", 0L, opening.remainingMs(500L))
    }

    @Test
    fun `the dialer in front ends the wait and a new tap starts a new one`() {
        val opening = DialerOpening()
        opening.tapped(1_000L, 1_000L)
        opening.seen(1_050L)
        assertEquals(0L, opening.remainingMs(1_100L))
        opening.tapped(2_000L, 2_000L)
        assertEquals(DialerOpening.LIMIT_MS, opening.remainingMs(2_000L))
    }

    @Test
    fun `the opened dialer is remembered after it was seen, until the child leaves it`() {
        val opening = DialerOpening()
        assertEquals("never opened", null, opening.sinceOpenedMs(1_000L))
        opening.tapped(1_000L, 1_000L)
        opening.seen(1_500L)
        assertTrue("a report from before says nothing", opening.seenSince(1_400L))
        assertFalse(opening.seenSince(1_600L))
        assertEquals(60_000L, opening.sinceOpenedMs(61_000L))
        assertEquals("a clock that went back says nothing", null, opening.sinceOpenedMs(500L))
        opening.left()
        assertEquals(null, opening.sinceOpenedMs(61_000L))
        opening.tapped(70_000L, 70_000L)
        assertEquals(1L, opening.sinceOpenedMs(70_001L))
        assertFalse("a new tap forgets the old sighting", opening.seenSince(1_400L))
    }

    @Test
    fun `the panel over the dialer has an end, and only a new tap starts it again`() {
        val opening = DialerOpening()
        opening.tapped(1_000L, 1_000L)
        assertEquals(null, opening.panelRemainingMs(4_000L))
        assertTrue(opening.mayStayUnderPanel(5_000L))
        assertEquals(1L, opening.panelRemainingMs(14_999L))
        assertEquals(0L, opening.panelRemainingMs(20_000L))
        assertTrue(opening.mayStayUnderPanel(14_999L))
        assertFalse("ten seconds after it was first seen", opening.mayStayUnderPanel(15_000L))
        opening.seen(15_100L)
        assertFalse("closed and pulled down again", opening.mayStayUnderPanel(15_200L))
        opening.tapped(20_000L, 20_000L)
        assertTrue("a new tap", opening.mayStayUnderPanel(21_000L))
        // Mutant: ask for the end before the call, and Lock comes over a running call.
        val service = listOf("src/main", "app/src/main").map(::File).first { it.isDirectory }
            .resolve("java/com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()
        val behind = service.substringAfter("private fun dialerBehindPanel(").substringBefore("\n    }")
        assertTrue(behind.indexOf("isInCall == true") in 0 until behind.indexOf("mayStayUnderPanel("))
        assertTrue(behind.indexOf("calls.isRinging()") in 0 until behind.indexOf("mayStayUnderPanel("))
    }

    private fun behindPanel(active: String?, vararg windows: String, resumed: String? = null, reported: String? = null) =
        LockEnforcementPolicy.isDialerBehindPanel(
            WindowSnapshot(active, windows.map { VisibleWindow(it, inPictureInPicture = false) }), OWN, facts, resumed, reported,
        )

    @Test
    fun `behind the panel the app that Android opened last decides`() {
        val panel = "com.android.systemui"
        assertTrue(behindPanel(panel, panel, resumed = DIALER))
        assertTrue("our own window is still in the list", behindPanel(panel, panel, OWN, resumed = DIALER))
        assertTrue("no window is named", behindPanel(null, resumed = DIALER))
        assertFalse("the child is on the home screen", behindPanel(panel, panel, resumed = HOME, reported = DIALER))
        assertFalse(behindPanel(panel, panel, resumed = GAME, reported = DIALER))
        assertFalse("the panel is no dialer", behindPanel(panel, panel, resumed = panel))
        assertFalse("home is in front", behindPanel(HOME, HOME, panel, resumed = DIALER))
        assertFalse("another app is in sight", behindPanel(panel, panel, GAME, resumed = DIALER))
    }

    @Test
    fun `a call can only be behind the panel when nothing else is in sight`() {
        val panel = "com.android.systemui"
        fun call(active: String?, vararg windows: String) = LockEnforcementPolicy.isOnlyPanelInSight(
            WindowSnapshot(active, windows.map { VisibleWindow(it, inPictureInPicture = false) }),
        )
        assertTrue(call(panel, panel))
        assertFalse("another app is in sight", call(panel, panel, GAME))
        assertFalse("home is in sight", call(HOME, HOME, panel))
        assertFalse("nothing is named", call(null))
    }

    @Test
    fun `the log line names kinds and no app`() {
        val line = LockEnforcementPolicy.describe(
            WindowSnapshot(GAME, listOf(GAME, HOME, DIALER, OWN).map { VisibleWindow(it, inPictureInPicture = false) }), OWN, facts,
        )
        assertEquals("active app, windows [app, home, dialer, ours]", line)
    }

    @Test
    fun `without usage access the last app that reported something decides, with only the panel in sight`() {
        val panel = "com.android.systemui"
        assertTrue(behindPanel(panel, panel, reported = DIALER))
        assertFalse(behindPanel(panel, panel, reported = HOME))
        assertTrue("nobody said anything since the tap", behindPanel(panel, panel, reported = null))
        assertFalse("home is in sight", behindPanel(panel, panel, HOME, reported = DIALER))
        assertFalse("our own window is in sight", behindPanel(panel, panel, OWN, reported = DIALER))
    }

    @Test
    fun `a late report of our own and Android's windows do not hide the dialer`() {
        val reports = mapOf(HOME to 1_000L, DIALER to 2_000L, OWN to 2_100L, "com.android.systemui" to 2_200L, "android" to 2_300L)
        assertEquals(DIALER, LockEnforcementPolicy.lastReportedApp(reports, OWN, sinceMs = 1_500L))
        assertEquals("home reported after it", HOME, LockEnforcementPolicy.lastReportedApp(reports + (HOME to 2_400L), OWN, sinceMs = 1_500L))
        assertEquals("another app reported after it", GAME, LockEnforcementPolicy.lastReportedApp(reports + (GAME to 2_400L), OWN, sinceMs = 1_500L))
        assertEquals(null, LockEnforcementPolicy.lastReportedApp(mapOf(OWN to 1L), OWN, sinceMs = 0L))
        assertEquals("a report from before the tap is old", null, LockEnforcementPolicy.lastReportedApp(mapOf(HOME to 1_000L), OWN, sinceMs = 1_500L))
    }

    @Test
    fun `only the first sight of the dialer after a tap counts as its report`() {
        val opening = DialerOpening()
        opening.tapped(1_000L, 1_000L)
        assertTrue(opening.seen(1_500L))
        assertFalse("an old window list can still name it", opening.seen(1_600L))
        opening.tapped(2_000L, 2_000L)
        assertTrue(opening.seen(2_500L))
    }

    @Test
    fun `only the dialer, home, Android and our own windows may be in sight`() {
        assertTrue("no window is named yet", waits(null))
        assertTrue(waits(OWN, OWN))
        assertTrue(waits(HOME, HOME, "com.android.systemui"))
        assertTrue(waits(DIALER, DIALER, OWN))
        assertFalse("another app in front", waits(GAME, GAME))
        assertFalse("another app beside it", waits(HOME, HOME, GAME))
    }

    private fun sosLeft(active: String?, vararg windows: String, pausedAt: Long? = 1_000L, named: Long? = 1_001L) =
        LockEnforcementPolicy.isSosLeftFor(
            WindowSnapshot(active, windows.map { VisibleWindow(it, inPictureInPicture = false) }), OWN, facts, pausedAt,
        ) { named }

    @Test
    fun `an app that was named before SOS left the front does not end SOS`() {
        assertTrue("named after it, without a window list", sosLeft(HOME))
        assertFalse("an old name", sosLeft(HOME, named = 999L))
        assertFalse("the same moment", sosLeft(HOME, named = 1_000L))
        assertFalse("never named", sosLeft(HOME, named = null))
        assertFalse("SOS never left the front", sosLeft(HOME, pausedAt = null))
        assertFalse("an old name, and the list shows something else", sosLeft(HOME, GAME, named = 999L))
        assertTrue("its window is in the list now", sosLeft(HOME, HOME, named = 999L))
    }

    @Test
    fun `only home or another app means that the child left SOS`() {
        assertTrue(sosLeft(HOME))
        assertTrue(sosLeft(HOME, HOME, "com.android.systemui"))
        assertTrue(sosLeft(GAME, GAME))
        assertFalse("no window is named", sosLeft(null))
        assertFalse("our own window", sosLeft(OWN, OWN, HOME))
        assertFalse("the panel", sosLeft("com.android.systemui", HOME))
        assertFalse("the dialer", sosLeft(DIALER, DIALER))
        assertFalse("a dialer beside it", sosLeft(HOME, HOME, DIALER))
    }

    private fun appOverSos(active: String?, vararg windows: String, pausedAt: Long? = 1_000L, named: Long? = 1_001L) =
        LockEnforcementPolicy.isAnotherAppOverSos(
            WindowSnapshot(active, windows.map { VisibleWindow(it, inPictureInPicture = false) }), OWN, facts, pausedAt,
        ) { named }

    @Test
    fun `during a countdown another app ends SOS and the home screen does not`() {
        assertTrue(appOverSos(GAME, GAME))
        assertTrue("named after it, without a window list", appOverSos(GAME))
        assertTrue("behind the panel", appOverSos("com.android.systemui", "com.android.systemui", GAME))
        assertFalse(appOverSos(HOME, HOME))
        assertFalse("home behind the panel", appOverSos("com.android.systemui", HOME))
        assertFalse("only the panel", appOverSos("com.android.systemui"))
        assertFalse("no window is named", appOverSos(null))
        assertFalse("our own window", appOverSos(OWN, OWN, GAME))
        assertFalse("the dialer", appOverSos(DIALER, DIALER))
        assertFalse("a dialer beside it", appOverSos(GAME, GAME, DIALER))
        assertFalse("a dialer behind the panel", appOverSos("com.android.systemui", GAME, DIALER))
        assertFalse("an old name", appOverSos(GAME, named = 999L))
        assertFalse("SOS never left the front", appOverSos("com.android.systemui", GAME, pausedAt = null))
    }

    @Test
    fun `the system UI in front is no dialer`() {
        assertFalse(LockEnforcementPolicy.isDialerInFront(WindowSnapshot("com.android.systemui", emptyList()), facts))
        assertFalse(LockEnforcementPolicy.isDialerInFront(WindowSnapshot(OWN, emptyList()), facts))
        assertTrue(LockEnforcementPolicy.isDialerInFront(WindowSnapshot(DIALER, emptyList()), facts))
    }

    @Test
    fun `a dialer behind the notification panel is on the screen too`() {
        fun visible(active: String?, vararg windows: String) = LockEnforcementPolicy.hasCallOrEmergencyWindow(
            WindowSnapshot(active, windows.map { VisibleWindow(it) }), OWN, facts,
        )
        assertTrue(visible("com.android.systemui", "com.android.systemui", DIALER))
        assertTrue(visible(DIALER))
        assertFalse(visible("com.android.systemui", "com.android.systemui", OWN))
        assertFalse(visible(null))
    }

    @Test
    fun `background recovery waits too, with the service and without it`() {
        for (service in listOf(true, false)) {
            val state = LockRecoveryPolicy.State(
                lockActive = true, lockShowing = false, sosOpen = false, serviceRunning = service, pinShowing = false,
                ringing = false, callRunning = false, sinceEmergencyDialerMs = null, dialerOpening = true,
            )
            assertEquals(LockRecoveryPolicy.Action.WAIT, LockRecoveryPolicy.decide(state))
        }
    }

    @Test
    fun `both call buttons start the wait and every raise of the service asks`() {
        val main = File("src/main").takeIf { it.isDirectory } ?: File("app/src/main")
        val lock = File(main, "java/com/familyshield/agent/commands/LockActivity.kt").readText()
        for (opener in listOf("private fun openEmergencyDialer()", "private fun openParentDialer(")) {
            val body = lock.substringAfter(opener).substringBefore("\n    }")
            val tapped = body.indexOf("dialerOpening.tapped(")
            assertTrue(opener, tapped >= 0 && tapped < body.indexOf("startActivity("))
        }
        val service = File(main, "java/com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()
        for (raise in listOf("private fun enforceLockState(", "private fun onUserPresentLockCheck()")) {
            val body = service.substringAfter(raise).substringBefore("\n    }")
            val asked = body.indexOf("if (waitsForDialer(snapshot)) return")
            assertTrue(raise, asked >= 0 && asked < body.indexOf("startActivity("))
        }
    }

    @Test
    fun `a dialer that was in front is looked at once more when the wait would be over`() {
        val main = File("src/main").takeIf { it.isDirectory } ?: File("app/src/main")
        val service = File(main, "java/com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()
        val seen = service.substringAfter("private fun waitsForDialer(").substringAfter("isDialerInFront(").substringBefore("return false")
        assertTrue(seen.contains("opening.seen("))
        assertTrue(seen.contains("main.postDelayed(dialerCheck, remainingMs)"))
        val asked = service.substringAfter("private fun waitsForDialer(").substringBefore("isDialerInFront(")
        assertTrue("what is left is read before the wait ends", asked.contains("opening.remainingMs("))
    }

    @Test
    fun `every Home of the block path asks for SOS right before it is sent`() {
        val main = File("src/main").takeIf { it.isDirectory } ?: File("app/src/main")
        val service = File(main, "java/com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()
        val page = service.substringAfter("private fun leaveBlockedPage(").substringBefore("\n    }")
        assertTrue(page.indexOf("if (!emergencyScreenOpen())") in 0 until page.indexOf("performGlobalAction("))
        val blocks = service.substringAfter("private fun enforceVisibleBlocks(").substringBefore("performGlobalAction(GLOBAL_ACTION_HOME)")
        assertTrue(blocks.contains("if (step.goHome && emergencyScreenOpen())"))
        assertFalse("the service asks for the opening too", service.contains("SosActivity.isShowing"))
    }

    private companion object {
        const val OWN = "com.osratech.child"
        const val DIALER = "com.android.phone"
        const val HOME = "com.example.home"
        const val GAME = "com.example.game"
    }
}
