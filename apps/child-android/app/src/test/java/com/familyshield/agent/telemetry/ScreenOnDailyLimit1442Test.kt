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
        // Ahmed note 2 (7369995060): dialogs opened from BlockActivity/LockActivity must NOT count as OSRA Home.
        assertFalse(ScreenOnUsagePolicy.shouldCountOwnWindow("android.app.AlertDialog", paired = true, screenInteractive = true, keyguardLocked = false))
        assertFalse(ScreenOnUsagePolicy.shouldCountOwnWindow("androidx.compose.ui.window.DialogWrapper", paired = true, screenInteractive = true, keyguardLocked = false))
    }

    @Test
    fun `1499 fail 4 - every OSRA screen counts on an unlocked paired phone, whatever its window class (Ahmed 7410550983)`() {
        // Mutant: re-adding a class check freezes Child Home whenever the class is stale or a dialog's.
        assertTrue(ScreenOnUsagePolicy.shouldCountOwnScreen(paired = true, screenInteractive = true, keyguardLocked = false))
        assertFalse(ScreenOnUsagePolicy.shouldCountOwnScreen(paired = false, screenInteractive = true, keyguardLocked = false))
        assertFalse(ScreenOnUsagePolicy.shouldCountOwnScreen(paired = true, screenInteractive = false, keyguardLocked = false))
        assertFalse(ScreenOnUsagePolicy.shouldCountOwnScreen(paired = true, screenInteractive = true, keyguardLocked = true))

        // #284 still holds: YouTube 1 min, then the block screen (counted to the bucket) 3 min.
        // The device total is 4 min; YouTube's own allowance sees only its 1 min.
        val day = LocalDate.of(2026, 12, 4)
        val t0 = 1_700_000_000_000L
        val counters = UsageCounters()
        counters.onForegroundEvent("com.google.android.youtube", t0, day)
        counters.onForegroundEvent(EssentialPackages.SCREEN_ON_HOME_BUCKET, t0 + 60_000L, day)
        // System UI ticks over OSRA repeat the bucket; the interval keeps running instead of closing.
        counters.onForegroundEvent(EssentialPackages.SCREEN_ON_HOME_BUCKET, t0 + 120_000L, day)
        val snap = counters.snapshot(t0 + 4 * 60_000L, day)
        assertEquals(1, snap["com.google.android.youtube"])
        assertEquals(4, EssentialPackages.sumDailyBudgetMinutes(snap))
    }

    @Test
    fun `1499 fail 4 - the System UI branch, the own-event branch and the Child Home tick all use recordOwnScreen`() {
        val acc = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val pairing = sourceFile("app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        val reporter = sourceFile("app/src/main/java/com/familyshield/agent/telemetry/UsageReporter.kt")
        val ownBranch = acc.substringAfter("if (eventPkg == packageName) {").substringBefore("return\n")
        assertTrue(ownBranch.contains("usage.recordOwnScreen("))
        val sysUiBranch = acc.substringAfter("} else if (foreground == packageName) {").substringBefore("}")
        assertTrue("a System UI tick over OSRA must not close the interval", sysUiBranch.contains("usage.recordOwnScreen("))
        val tick = pairing.substringAfter("onRefresh = {").substringBefore("isResumed = {")
        assertTrue("the 60 s Child Home tick keeps the interval open", tick.contains(".recordOwnScreen("))
        val body = reporter.substringAfter("fun recordOwnScreen(").substringBefore("@Volatile private var lastOwnScreenCounted")
        assertTrue(body.contains("ScreenOnUsagePolicy.shouldCountOwnScreen("))
        assertTrue(body.contains("recordOwnWindow(ts)") && body.contains("recordOwnHome(ts)"))
        assertTrue("decisions are logged for the next handset run", body.contains("Log.i(TAG, \"screen-time:"))
        assertTrue(UsageReporter.OWN_SCREEN_REPEAT_MS < 4 * 60_000L)
    }

    @Test
    fun `recordForeground enforces screen-interactive and unlocked keyguard so lock-screen wakes never charge daily limit (Ahmed 7369995060)`() {
        // Mutant: skipping shouldCountScreenTime in recordForeground lets com.android.systemui
        // lock-screen events open an interval that screen-off credits to totalMinutes.
        assertTrue(ScreenOnUsagePolicy.shouldCountScreenTime(screenInteractive = true, keyguardLocked = false))
        assertFalse(ScreenOnUsagePolicy.shouldCountScreenTime(screenInteractive = false, keyguardLocked = false))
        assertFalse(ScreenOnUsagePolicy.shouldCountScreenTime(screenInteractive = true, keyguardLocked = true))
        assertFalse(ScreenOnUsagePolicy.shouldCountScreenTime(screenInteractive = false, keyguardLocked = true))

        // Simulate unlocked app for 30 s, then keyguard lock -> lock-screen systemui wake at +60 s -> screen off at +120 s.
        // Because recordForeground closes the open interval on locked keyguard and never opens systemui, used time stays 0 min (30 s).
        val day = LocalDate.of(2026, 12, 3)
        val t0 = 1_700_000_000_000L
        val counters = UsageCounters()
        counters.onForegroundEvent("com.google.android.youtube", t0, day)
        // Lock-screen wake arrives while keyguardLocked == true: recordForeground calls onForegroundEnded instead of onForegroundEvent.
        if (ScreenOnUsagePolicy.shouldCountScreenTime(screenInteractive = true, keyguardLocked = true)) {
            counters.onForegroundEvent("com.android.systemui", t0 + 30_000L, day)
        } else {
            counters.onForegroundEnded(t0 + 30_000L, day)
        }
        // Multiple subsequent lock-screen wakes while still locked must keep totalMinutes at 0.
        counters.onForegroundEnded(t0 + 90_000L, day)
        counters.onForegroundEnded(t0 + 150_000L, day)
        assertEquals(0, counters.totalMinutes(t0 + 180_000L, day))

        val reporter = sourceFile("app/src/main/java/com/familyshield/agent/telemetry/UsageReporter.kt")
        val fgStart = reporter.indexOf("fun recordForeground(")
        val fgEnd = reporter.indexOf("fun recordOwnWindow(", fgStart)
        val fgBody = reporter.substring(fgStart, fgEnd)
        assertTrue(
            "UsageReporter.recordForeground must gate on ScreenOnUsagePolicy.shouldCountScreenTime(isScreenInteractive(), isKeyguardLocked())",
            fgBody.contains("ScreenOnUsagePolicy.shouldCountScreenTime(isScreenInteractive(), isKeyguardLocked())"),
        )
        assertTrue(
            "UsageReporter.recordForeground must close any open interval via recordOwnWindow(ts) when locked or screen-off",
            fgBody.contains("activeForegroundPkg = null") &&
                fgBody.contains("recordOwnWindow(ts)"),
        )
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

        // 1499 fail 4: the service no longer gates on the window class; every own screen goes through recordOwnScreen.
        assertTrue(acc.contains("usage.recordOwnScreen("))
        assertFalse("no own-screen path may close the interval without the screen-time rule", acc.contains("usage.recordOwnWindow("))
        assertTrue(pairing.contains(".usageReporter().recordOwnHome("))
        assertTrue(reporter.contains("fun recordOwnHome("))
        assertTrue(reporter.contains("isKeyguardLocked()"))
        assertTrue(reporter.contains("pkg != com.familyshield.agent.enforcement.EssentialPackages.SCREEN_ON_HOME_BUCKET"))
        val recordOwnHomeIdx = reporter.indexOf("fun recordOwnHome(")
        val onScreenOffIdx = reporter.indexOf("suspend fun onScreenOff(", recordOwnHomeIdx)
        val recordOwnHomeBody = reporter.substring(recordOwnHomeIdx, onScreenOffIdx)
        assertTrue(
            "Codex #1467: recordOwnHome must enforce unlocked-screen state itself for direct Child Home resume callers",
            recordOwnHomeBody.contains("ScreenOnUsagePolicy.shouldCountOwnWindow(") &&
                recordOwnHomeBody.contains("isScreenInteractive()") &&
                recordOwnHomeBody.contains("isKeyguardLocked()"),
        )
    }

    @Test
    fun `mixed sub-minute Child Home plus Settings totals 1 minute on child budget, Child Home, LiveActivity, and upload while keeping per-app rounding separate (Codex #1467)`() {
        // Mutant: summing integer-truncated per-app minutes instead of raw ms produces 0 minutes for
        // 30 s on unlocked Child Home + 30 s in Settings across both child budget and telemetry upload.
        val day = LocalDate.of(2026, 12, 3)
        val t0 = 1_700_000_000_000L
        val counters = UsageCounters()
        counters.onForegroundEvent(EssentialPackages.SCREEN_ON_HOME_BUCKET, t0, day)
        counters.onForegroundEvent("com.android.settings", t0 + 30_000L, day)
        val t60 = t0 + 60_000L

        assertTrue("per-app snapshot keeps individual <60 s apps at 0", counters.snapshot(t60, day).isEmpty())
        assertEquals("combined duration reaches 1 whole minute", 1, counters.totalMinutes(t60, day))

        val ruleSet = com.familyshield.agent.network.dto.RuleSetDto(
            id = "r-1",
            childId = "c-1",
            screenTime = com.familyshield.agent.network.dto.ScreenTimeRuleDto(
                dailyLimitMinutes = 1,
                weekendLimitMinutes = 1,
                bedtimeStart = "23:00",
                bedtimeEnd = "23:00",
                schoolHours = com.familyshield.agent.network.dto.SchoolHoursDto(days = emptyList()),
            ),
        )
        val noon = java.time.ZonedDateTime.of(2026, 12, 3, 12, 0, 0, 0, java.time.ZoneId.of("UTC"))
        assertEquals(
            com.familyshield.agent.data.RuleRepository.Decision.TIME_LIMIT_REACHED,
            com.familyshield.agent.data.RuleEngine().evaluate(
                ruleSet = ruleSet,
                packageId = "com.google.android.youtube",
                now = noon,
                minutesUsedToday = counters.snapshot(t60, day),
                totalMinutesUsedToday = counters.totalMinutes(t60, day),
            ),
        )
        val budget = com.familyshield.agent.ui.home.ChildHomePolicy.timeBudget(
            ruleSet = ruleSet,
            now = noon,
            minutesUsedToday = counters.snapshot(t60, day),
            localBonusMinutes = 0,
            totalMinutesOverride = counters.totalMinutes(t60, day),
        )
        assertEquals(1, budget.usedMinutes)
        assertEquals(0, budget.remainingMinutes)
        val live = liveActivityPayload(
            counters.snapshot(t60, day),
            "com.android.settings",
            totalMinutesOverride = counters.totalMinutes(t60, day),
        )
        assertEquals(1, live.payload["minutes"])

        // Upload aggregation path: 30 s Home + 30 s Settings => totalMinutes == 1 while per-app minutes stays empty.
        val events = listOf(
            UsageEventEntity(packageId = EssentialPackages.SCREEN_ON_HOME_BUCKET, timestamp = t0),
            UsageEventEntity(packageId = "com.android.settings", timestamp = t0 + 30_000L),
        )
        val w1 = computePerAppMinutes(events, windowEnd = t60, ownPackage = EssentialPackages.OWN_PACKAGE)
        assertEquals(1, w1.totalMinutes)
        assertTrue("per-app display rounding remains separate", w1.minutes.isEmpty())
        assertEquals(30_000L, w1.remainderMs[EssentialPackages.SCREEN_ON_HOME_BUCKET])
        assertEquals(30_000L, w1.remainderMs["com.android.settings"])
        assertEquals("exact 60 s total leaves no total remainder", 0L, w1.totalRemainderMs)
        assertFalse(w1.persistedRemainderMap().containsKey(TOTAL_USAGE_REMAINDER_KEY))

        // Second identical 60 s window carries per-app remainders to 1 min each without double-counting totalMinutes.
        val events2 = listOf(
            UsageEventEntity(packageId = EssentialPackages.SCREEN_ON_HOME_BUCKET, timestamp = t60),
            UsageEventEntity(packageId = "com.android.settings", timestamp = t60 + 30_000L),
        )
        val w2 = computePerAppMinutes(events2, windowEnd = t60 + 60_000L, ownPackage = EssentialPackages.OWN_PACKAGE, carriedMs = w1.persistedRemainderMap())
        assertEquals("window 2 uploads 1 more minute (2 total across 120 s, never double-counted)", 1, w2.totalMinutes)
        assertEquals(1, w2.minutes[EssentialPackages.SCREEN_ON_HOME_BUCKET])
        assertEquals(1, w2.minutes["com.android.settings"])

        // Cross-window mixed carry: 30 s Home in window A + 30 s Settings in window B => 0 then 1.
        val wA = computePerAppMinutes(
            listOf(UsageEventEntity(packageId = EssentialPackages.SCREEN_ON_HOME_BUCKET, timestamp = t0)),
            windowEnd = t0 + 30_000L,
            ownPackage = EssentialPackages.OWN_PACKAGE,
        )
        assertEquals(0, wA.totalMinutes)
        assertEquals(30_000L, wA.totalRemainderMs)
        assertEquals(30_000L, wA.persistedRemainderMap()[TOTAL_USAGE_REMAINDER_KEY])
        val wB = computePerAppMinutes(
            listOf(UsageEventEntity(packageId = "com.android.settings", timestamp = t0 + 30_000L)),
            windowEnd = t60,
            ownPackage = EssentialPackages.OWN_PACKAGE,
            carriedMs = wA.persistedRemainderMap(),
        )
        assertEquals(1, wB.totalMinutes)
        assertTrue(wB.minutes.isEmpty())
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
