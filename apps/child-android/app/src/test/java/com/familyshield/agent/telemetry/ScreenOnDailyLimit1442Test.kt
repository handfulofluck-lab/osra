package com.familyshield.agent.telemetry

import com.familyshield.agent.data.UsageCounters
import com.familyshield.agent.data.db.UsageEventEntity
import com.familyshield.agent.enforcement.EssentialPackages
import java.io.File
import java.time.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1442 (Ahmed & Karim decision, 2 Dec): screen-time daily limit counts whenever the screen is ON
 * and unlocked (including OSRA Home, launcher, and Settings) while keeping essential surfaces
 * uncovered by the block screen (#165, #1096) and preserving #284 (waiting on a block/lock overlay
 * never charges the blocked app behind it).
 */
class ScreenOnDailyLimit1442Test {

    @Test
    fun `ScreenOnUsagePolicy counts unlocked OSRA Home and excludes overlays, setup, screen-off, and keyguard`() {
        // Mutant: returning false for PairingActivity freezes the countdown on OSRA Home;
        // returning true for BlockActivity/LockActivity breaks #284.
        assertTrue(
            ScreenOnUsagePolicy.shouldCountOwnWindow(
                className = "com.familyshield.agent.setup.PairingActivity",
                paired = true,
                screenInteractive = true,
                keyguardLocked = false,
            ),
        )
        for (overlay in listOf(
            "com.familyshield.agent.enforcement.BlockActivity",
            "com.familyshield.agent.commands.LockActivity",
            "com.familyshield.agent.commands.RingActivity",
            "com.familyshield.agent.security.TamperGuardActivity",
            "com.familyshield.agent.sos.SosActivity",
        )) {
            assertFalse(
                "$overlay must NOT count as OSRA Home screen-on usage",
                ScreenOnUsagePolicy.shouldCountOwnWindow(overlay, paired = true, screenInteractive = true, keyguardLocked = false),
            )
        }
        assertFalse(ScreenOnUsagePolicy.shouldCountOwnWindow("com.familyshield.agent.setup.PairingActivity", paired = false, screenInteractive = true, keyguardLocked = false))
        assertFalse(ScreenOnUsagePolicy.shouldCountOwnWindow("com.familyshield.agent.setup.PairingActivity", paired = true, screenInteractive = false, keyguardLocked = false))
        assertFalse(ScreenOnUsagePolicy.shouldCountOwnWindow("com.familyshield.agent.setup.PairingActivity", paired = true, screenInteractive = true, keyguardLocked = true))
    }

    @Test
    fun `UsageCounters and computePerAppMinutes count OSRA Home screen-on minutes while OWN_PACKAGE still closes blocked overlays (#284)`() {
        val day = LocalDate.of(2026, 12, 3)
        val t0 = 1_700_000_000_000L
        val counters = UsageCounters()
        counters.onForegroundEvent(EssentialPackages.SCREEN_ON_HOME_BUCKET, t0, day)
        val snapAfter3Min = counters.snapshot(t0 + 3 * 60_000L, day)
        assertEquals(3, EssentialPackages.sumDailyBudgetMinutes(snapAfter3Min))

        // Screen off ends the interval so time after screen-off never counts.
        counters.onForegroundEnded(t0 + 3 * 60_000L, day)
        val snapAfterScreenOff = counters.snapshot(t0 + 8 * 60_000L, day)
        assertEquals(3, EssentialPackages.sumDailyBudgetMinutes(snapAfterScreenOff))

        // Aggregation path: SCREEN_ON_HOME_BUCKET earns 3 min, while OWN_PACKAGE closes YouTube at 1 min (#284).
        val events = listOf(
            UsageEventEntity(packageId = "com.google.android.youtube", timestamp = t0),
            UsageEventEntity(packageId = EssentialPackages.OWN_PACKAGE, timestamp = t0 + 60_000L),
            UsageEventEntity(packageId = EssentialPackages.SCREEN_ON_HOME_BUCKET, timestamp = t0 + 2 * 60_000L),
        )
        val agg = computePerAppMinutes(events, windowEnd = t0 + 5 * 60_000L, ownPackage = EssentialPackages.OWN_PACKAGE)
        assertEquals(1, agg.minutes["com.google.android.youtube"])
        assertEquals(3, agg.minutes[EssentialPackages.SCREEN_ON_HOME_BUCKET])
        assertEquals(4, agg.minutes.values.sum())
    }

    @Test
    fun `counting and covering stay separate - essential surfaces remain uncovered (#165, #1096)`() {
        assertTrue(EssentialPackages.isEssential(EssentialPackages.OWN_PACKAGE))
        assertTrue(EssentialPackages.isEssential("com.android.settings"))
        assertTrue(EssentialPackages.isEssential("com.sec.android.app.launcher"))
        assertTrue(EssentialPackages.isEssential("com.android.dialer"))
        assertTrue(EssentialPackages.isEssential("com.android.emergency"))
    }

    @Test
    fun `AccessibilityMonitorService, PairingActivity, and UsageReporter wire screen-on home counting and hide synthetic bucket from appUsage`() {
        val acc = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val pairing = sourceFile("app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val reporter = sourceFile("app/src/main/java/com/familyshield/agent/telemetry/UsageReporter.kt")

        assertTrue(acc.contains("ScreenOnUsagePolicy.shouldCountOwnWindow("))
        assertTrue(acc.contains("usage.recordOwnHome("))
        assertTrue(pairing.contains(".usageReporter().recordOwnHome("))
        assertTrue(reporter.contains("fun recordOwnHome("))
        assertTrue(reporter.contains("isKeyguardLocked()"))
        assertTrue(reporter.contains("pkg != com.familyshield.agent.enforcement.EssentialPackages.SCREEN_ON_HOME_BUCKET"))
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
