package com.familyshield.agent.telemetry

import com.familyshield.agent.data.UsageCounters
import com.familyshield.agent.enforcement.EssentialPackages
import java.io.File
import java.time.LocalDate
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1554 (Karim, 5 Dec, Flip4): time on OSRA's own block and lock screens never counts toward the daily
 * limit (Karim's 3 Dec decision). On 1517 a child sitting on "Daily limit reached" used up the extra time
 * the parent had just granted (+33 min in 32 min).
 *
 * Mutants: drop `!freeScreenVisible` from the policy, drop the tracker from recordOwnScreen, drop the
 * lifecycle registration, or drop the interval close on resume; each turns a test here red.
 */
class FreeEnforcementScreens1554Test {

    @After fun tearDown() = EnforcementScreenTracker.reset()

    @Test fun `a free enforcement screen in front stops the OSRA screen-time bucket`() {
        assertTrue(ScreenOnUsagePolicy.shouldCountOwnScreen(paired = true, screenInteractive = true, keyguardLocked = false))
        assertFalse(
            ScreenOnUsagePolicy.shouldCountOwnScreen(
                paired = true, screenInteractive = true, keyguardLocked = false, freeScreenVisible = true,
            ),
        )
    }

    @Test fun `the tracker knows each enforcement screen and ignores Child Home`() {
        for (name in listOf(
            "com.familyshield.agent.enforcement.BlockActivity",
            "com.familyshield.agent.ui.request.AskParentActivity",
            "com.familyshield.agent.commands.LockActivity",
            "com.familyshield.agent.location.LocationOffBlockActivity",
            "com.familyshield.agent.commands.RingActivity",
            "com.familyshield.agent.security.TamperGuardActivity",
            "com.familyshield.agent.security.TamperGuardTaskActivity",
            "com.familyshield.agent.security.TamperGuardRingActivity",
            "com.familyshield.agent.sos.SosActivity",
        )) {
            EnforcementScreenTracker.reset()
            EnforcementScreenTracker.onResumed(name, 0L)
            assertTrue(name, EnforcementScreenTracker.isFreeScreenVisible())
            EnforcementScreenTracker.onPaused(name)
            assertFalse(name, EnforcementScreenTracker.isFreeScreenVisible())
        }
        EnforcementScreenTracker.onResumed("com.familyshield.agent.setup.PairingActivity", 0L)
        assertFalse("Child Home still counts", EnforcementScreenTracker.isFreeScreenVisible())
    }

    @Test fun `block over lock stays free until both are gone`() {
        EnforcementScreenTracker.onResumed("com.familyshield.agent.commands.LockActivity", 0L)
        EnforcementScreenTracker.onResumed("com.familyshield.agent.enforcement.BlockActivity", 0L)
        EnforcementScreenTracker.onPaused("com.familyshield.agent.enforcement.BlockActivity")
        assertTrue(EnforcementScreenTracker.isFreeScreenVisible())
        EnforcementScreenTracker.onPaused("com.familyshield.agent.commands.LockActivity")
        assertFalse(EnforcementScreenTracker.isFreeScreenVisible())
    }

    @Test fun `a replaced instance's late pause or destroy never untracks the new one`() {
        // Codex, #1555 review: BlockActivity A pauses, B (same class) resumes, then A's destroy arrives.
        val block = "com.familyshield.agent.enforcement.BlockActivity"
        val a = Any()
        val b = Any()
        EnforcementScreenTracker.onResumed(block, 0L, instance = a)
        EnforcementScreenTracker.onPaused(block, a)
        EnforcementScreenTracker.onResumed(block, 0L, instance = b)
        EnforcementScreenTracker.onPaused(block, a) // A's onActivityDestroyed
        assertTrue("B is still in front, so its time stays free", EnforcementScreenTracker.isFreeScreenVisible())
        assertFalse(
            ScreenOnUsagePolicy.shouldCountOwnScreen(
                paired = true, screenInteractive = true, keyguardLocked = false,
                freeScreenVisible = EnforcementScreenTracker.isFreeScreenVisible(),
            ),
        )
        EnforcementScreenTracker.onPaused(block, b)
        assertFalse(EnforcementScreenTracker.isFreeScreenVisible())
    }

    @Test fun `showing a free screen closes the open interval at once`() {
        var closedAt: Long? = null
        EnforcementScreenTracker.setOnFreeScreenShown { closedAt = it }
        EnforcementScreenTracker.onResumed("com.familyshield.agent.enforcement.BlockActivity", 42L)
        assertEquals(42L, closedAt)
    }

    @Test fun `Karim's Flip4 case - 32 minutes on the block screen add nothing`() {
        // Child Home 2 min, then "Daily limit reached" for 32 min: the interval ends when the block screen
        // shows (recordOwnWindow -> onForegroundEnded), so only the 2 Home minutes count.
        val day = LocalDate.of(2026, 12, 5)
        val t0 = 1_700_000_000_000L
        val counters = UsageCounters()
        counters.onForegroundEvent(EssentialPackages.SCREEN_ON_HOME_BUCKET, t0, day)
        counters.onForegroundEnded(t0 + 2 * 60_000L, day)
        val snap = counters.snapshot(t0 + 34 * 60_000L, day)
        assertEquals(2, EssentialPackages.sumDailyBudgetMinutes(snap))
    }

    @Test fun `wiring - recordOwnScreen asks the tracker, the reporter closes on show, the app registers callbacks`() {
        val reporter = sourceFile("app/src/main/java/com/familyshield/agent/telemetry/UsageReporter.kt")
        val body = reporter.substringAfter("fun recordOwnScreen(").substringBefore("@Volatile private var lastOwnScreenCounted")
        assertTrue(body.contains("freeScreenVisible = EnforcementScreenTracker.isFreeScreenVisible()"))
        assertTrue(reporter.contains("EnforcementScreenTracker.setOnFreeScreenShown { ts -> recordOwnWindow(ts) }"))
        val app = sourceFile("app/src/main/java/com/familyshield/agent/FamilyShieldApp.kt")
        assertTrue(app.contains("registerActivityLifecycleCallbacks("))
        assertTrue(app.contains("EnforcementScreenTracker.onResumed(activity.javaClass.name, instance = activity)"))
        assertTrue(app.contains("EnforcementScreenTracker.onPaused(activity.javaClass.name, activity)"))
    }

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
