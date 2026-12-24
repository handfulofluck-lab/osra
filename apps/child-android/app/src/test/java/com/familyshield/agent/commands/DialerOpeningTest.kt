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
        opening.tapped(1_000L)
        assertEquals(DialerOpening.LIMIT_MS, opening.remainingMs(1_000L))
        assertEquals("asking does not make it longer", 1L, opening.remainingMs(1_000L + DialerOpening.LIMIT_MS - 1L))
        assertEquals(0L, opening.remainingMs(1_000L + DialerOpening.LIMIT_MS))
        assertEquals("a clock that went back holds nothing", 0L, opening.remainingMs(500L))
    }

    @Test
    fun `the dialer in front ends the wait and a new tap starts a new one`() {
        val opening = DialerOpening()
        opening.tapped(1_000L)
        opening.seen()
        assertEquals(0L, opening.remainingMs(1_100L))
        opening.tapped(2_000L)
        assertEquals(DialerOpening.LIMIT_MS, opening.remainingMs(2_000L))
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
        assertTrue(seen.contains("opening.seen()"))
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
