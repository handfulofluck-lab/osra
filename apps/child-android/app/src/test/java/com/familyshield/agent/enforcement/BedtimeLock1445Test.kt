package com.familyshield.agent.enforcement

import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.network.dto.ScreenTimeRuleDto
import java.io.File
import java.time.ZoneId
import java.time.ZonedDateTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1445: Scheduled bedtime locks the child phone via [LockActivity] (`MODE_BEDTIME`) with
 * Emergency call, Call a parent, and `alwaysAllowedApps` shortcuts, skipping unpaired /
 * consent-paused / setup-incomplete devices (#1096), respecting manual parent locks, and
 * auto-dismissing when bedtime ends or when parent unlocks the current bedtime window.
 */
class BedtimeLock1445Test {

    private val zone = ZoneId.of("UTC")

    private fun rules(start: String = "21:00", end: String = "07:00", alwaysAllowed: List<String> = emptyList()) =
        RuleSetDto(
            id = "r-1",
            childId = "c-1",
            screenTime = ScreenTimeRuleDto(bedtimeStart = start, bedtimeEnd = end),
            alwaysAllowedApps = alwaysAllowed,
        )

    private fun at(day: Int, hour: Int, minute: Int = 0): ZonedDateTime =
        ZonedDateTime.of(2026, 12, day, hour, minute, 0, 0, zone)

    @Test
    fun `activeWindowId handles overnight wrap and keeps one window id across midnight`() {
        // Mutant: keying by local date without shifting past-midnight times breaks parent unlock at 23:30 once clock passes 00:00.
        val rs = rules("21:00", "07:00")
        assertNull(BedtimeLockPolicy.activeWindowId(rs, at(3, 20, 59)))
        assertEquals("2026-12-03|21:00-07:00", BedtimeLockPolicy.activeWindowId(rs, at(3, 21, 0)))
        assertEquals("2026-12-03|21:00-07:00", BedtimeLockPolicy.activeWindowId(rs, at(3, 23, 30)))
        assertEquals("2026-12-03|21:00-07:00", BedtimeLockPolicy.activeWindowId(rs, at(4, 2, 15)))
        assertNull(BedtimeLockPolicy.activeWindowId(rs, at(4, 7, 0)))
        // Next night is a distinct window id so bedtime locks normally again.
        assertEquals("2026-12-04|21:00-07:00", BedtimeLockPolicy.activeWindowId(rs, at(4, 21, 0)))
        // Equal start and end disables bedtime.
        assertNull(BedtimeLockPolicy.activeWindowId(rules("07:00", "07:00"), at(3, 7, 0)))
    }

    @Test
    fun `effectiveLockMode locks during bedtime only when paired, consented, setup complete, and not parent-unlocked`() {
        // Mutant: omitting any of the four guards locks an unpaired phone, enforces while consent is
        // paused (ADR-0008), locks during onboarding (#1096), or re-locks after parent unlock.
        val rs = rules("21:00", "07:00")
        val inside = at(3, 22, 0)
        val outside = at(3, 18, 0)

        assertEquals(
            BedtimeLockPolicy.MODE_BEDTIME,
            BedtimeLockPolicy.effectiveLockMode(LockState.MODE_NONE, rs, inside, paired = true, consentPaused = false, setupIncomplete = false, suppressedWindowId = null),
        )
        assertEquals(
            LockState.MODE_NONE,
            BedtimeLockPolicy.effectiveLockMode(LockState.MODE_NONE, rs, outside, paired = true, consentPaused = false, setupIncomplete = false, suppressedWindowId = null),
        )
        assertEquals(
            LockState.MODE_NONE,
            BedtimeLockPolicy.effectiveLockMode(LockState.MODE_NONE, rs, inside, paired = false, consentPaused = false, setupIncomplete = false, suppressedWindowId = null),
        )
        assertEquals(
            LockState.MODE_NONE,
            BedtimeLockPolicy.effectiveLockMode(LockState.MODE_NONE, rs, inside, paired = true, consentPaused = true, setupIncomplete = false, suppressedWindowId = null),
        )
        assertEquals(
            LockState.MODE_NONE,
            BedtimeLockPolicy.effectiveLockMode(LockState.MODE_NONE, rs, inside, paired = true, consentPaused = false, setupIncomplete = true, suppressedWindowId = null),
        )

        // Parent unlock suppresses the current window across midnight, NOT the next night or an edited schedule.
        val tonightId = BedtimeLockPolicy.activeWindowId(rs, inside)!!
        assertEquals(
            LockState.MODE_NONE,
            BedtimeLockPolicy.effectiveLockMode(LockState.MODE_NONE, rs, at(4, 2, 0), paired = true, consentPaused = false, setupIncomplete = false, suppressedWindowId = tonightId),
        )
        assertEquals(
            BedtimeLockPolicy.MODE_BEDTIME,
            BedtimeLockPolicy.effectiveLockMode(LockState.MODE_NONE, rs, at(4, 21, 0), paired = true, consentPaused = false, setupIncomplete = false, suppressedWindowId = tonightId),
        )
        assertEquals(
            BedtimeLockPolicy.MODE_BEDTIME,
            BedtimeLockPolicy.effectiveLockMode(LockState.MODE_NONE, rules("21:30", "07:00"), at(3, 22, 0), paired = true, consentPaused = false, setupIncomplete = false, suppressedWindowId = tonightId),
        )
    }

    @Test
    fun `manual parent lock takes precedence over bedtime and survives bedtime end`() {
        // Mutant: letting bedtime overwrite manual LockState would unlock a manually locked phone at 07:00.
        val rs = rules("21:00", "07:00")
        assertEquals(
            LockActivity.MODE_LOCKED,
            BedtimeLockPolicy.effectiveLockMode(LockActivity.MODE_LOCKED, rs, at(3, 22, 0), paired = true, consentPaused = false, setupIncomplete = false, suppressedWindowId = null),
        )
        assertEquals(
            LockActivity.MODE_LOCKED,
            BedtimeLockPolicy.effectiveLockMode(LockActivity.MODE_LOCKED, rs, at(4, 7, 5), paired = true, consentPaused = false, setupIncomplete = false, suppressedWindowId = null),
        )
    }

    @Test
    fun `LockEnforcementPolicy, LockScreenPolicy, and KeyguardPolicy enforce bedtime identically to Lock`() {
        // Mutant: omitting MODE_BEDTIME from LOCKING_MODES leaves bedtime unable to re-raise over Home/apps or finish cleanly.
        assertTrue(LockEnforcementPolicy.isLockingMode(BedtimeLockPolicy.MODE_BEDTIME))
        assertEquals(
            LockScreenPolicy.Decision.Show(BedtimeLockPolicy.MODE_BEDTIME),
            LockScreenPolicy.resolve(BedtimeLockPolicy.MODE_BEDTIME, LockActivity.MODE_BEDTIME),
        )
        assertEquals(
            LockScreenPolicy.Decision.Finish,
            LockScreenPolicy.resolve(LockState.MODE_NONE, LockActivity.MODE_DISMISS),
        )
        assertTrue(
            "bedtime must defer to keyguard so PIN bouncer stays reachable (#87)",
            KeyguardPolicy.shouldDeferToKeyguard(BedtimeLockPolicy.MODE_BEDTIME, keyguardLocked = true),
        )
        assertFalse(KeyguardPolicy.shouldDeferToKeyguard(BedtimeLockPolicy.MODE_BEDTIME, keyguardLocked = false))

        val facts = object : PackageFacts {
            override fun dialerRoleHolders(): Set<String> = setOf("com.google.android.dialer")
            override fun isSystemApp(pkg: String): Boolean = pkg == "com.android.emergency" || pkg == "com.android.systemui"
            override fun homePackages(): Set<String> = setOf("com.android.launcher3")
        }
        val own = "com.familyshield.agent"
        val alwaysAllowed = setOf("com.whatsapp", "com.android.settings")
        // Non-allowed app and launcher raise bedtime lock; always-allowed WhatsApp and emergency dialer stay exempt; Settings stays denied.
        assertTrue(LockEnforcementPolicy.shouldReraise(BedtimeLockPolicy.MODE_BEDTIME, "com.google.android.youtube", own, facts, alwaysAllowed))
        assertTrue(LockEnforcementPolicy.shouldReraise(BedtimeLockPolicy.MODE_BEDTIME, "com.android.launcher3", own, facts, alwaysAllowed))
        assertTrue(LockEnforcementPolicy.shouldReraise(BedtimeLockPolicy.MODE_BEDTIME, "com.android.settings", own, facts, alwaysAllowed))
        assertFalse(LockEnforcementPolicy.shouldReraise(BedtimeLockPolicy.MODE_BEDTIME, "com.whatsapp", own, facts, alwaysAllowed))
        assertFalse(LockEnforcementPolicy.shouldReraise(BedtimeLockPolicy.MODE_BEDTIME, "com.google.android.dialer", own, facts, alwaysAllowed))
        assertFalse(LockEnforcementPolicy.shouldReraise(BedtimeLockPolicy.MODE_BEDTIME, "com.android.emergency", own, facts, alwaysAllowed))
    }

    @Test
    fun `millisUntilNextBoundary schedules exact start and end wakeups bounded to 1s to 15m`() {
        val rs = rules("21:00", "07:00")
        assertEquals(60_000L, BedtimeLockPolicy.millisUntilNextBoundary(rs, at(3, 20, 59)))
        assertEquals(60_000L, BedtimeLockPolicy.millisUntilNextBoundary(rs, at(4, 6, 59)))
        assertEquals(BedtimeLockPolicy.MAX_BOUNDARY_DELAY_MS, BedtimeLockPolicy.millisUntilNextBoundary(rs, at(3, 15, 0)))
        assertNull(BedtimeLockPolicy.millisUntilNextBoundary(rules("07:00", "07:00"), at(3, 15, 0)))
    }

    @Test
    fun `late-delivered unlock, missing ts, or resume during bedtime never suppresses tonight's bedtime lock (osra-security#118, Claude 7370842551)`() {
        // Mutant 1: ignoring command issue timestamp lets an afternoon (18:00) unlock delivered at 21:10 disable tonight's bedtime lock.
        // Mutant 2: letting `resume` share `unlock()` lifts the bedtime lock when a parent ends a manual Pause during bedtime.
        val rs = rules("21:00", "07:00")
        val handledAt = at(3, 21, 10)

        // Afternoon unlock (18:00Z) delivered after bedtime starts (21:10Z) -> must NOT suppress tonight's bedtime.
        assertNull(
            BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(
                ruleSet = rs,
                commandType = "unlock",
                issuedAtIso = "2026-12-03T18:00:00Z",
                handledAt = handledAt,
            ),
        )
        // Previous night's bedtime unlock (22:00Z on Dec 2) delivered on Dec 3 -> must NOT suppress Dec 3 bedtime.
        assertNull(
            BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(
                ruleSet = rs,
                commandType = "unlock",
                issuedAtIso = "2026-12-02T22:00:00Z",
                handledAt = handledAt,
            ),
        )
        // Missing or malformed timestamp -> clears manual lock only, never suppresses bedtime.
        assertNull(BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(rs, "unlock", null, handledAt))
        assertNull(BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(rs, "unlock", "", handledAt))
        assertNull(BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(rs, "unlock", "not-a-timestamp", handledAt))

        // Pause during bedtime followed by `resume` issued inside bedtime -> ends Pause only; bedtime lock stays active.
        val suppressedByResume = BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(
            ruleSet = rs,
            commandType = "resume",
            issuedAtIso = "2026-12-03T21:05:00Z",
            handledAt = handledAt,
        )
        assertNull("resume must never suppress bedtime", suppressedByResume)
        assertEquals(
            BedtimeLockPolicy.MODE_BEDTIME,
            BedtimeLockPolicy.effectiveLockMode(
                manualLockMode = LockState.MODE_NONE,
                ruleSet = rs,
                now = handledAt,
                paired = true,
                consentPaused = false,
                setupIncomplete = false,
                suppressedWindowId = suppressedByResume,
            ),
        )

        // Explicit `unlock` issued inside tonight's active bedtime window (21:05Z -> handled 21:10Z, or 23:55Z -> handled 00:05Z) DOES suppress tonight's window.
        val suppressedByUnlock = BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(
            ruleSet = rs,
            commandType = "unlock",
            issuedAtIso = "2026-12-03T21:05:00Z",
            handledAt = handledAt,
        )
        assertEquals("2026-12-03|21:00-07:00", suppressedByUnlock)
        assertEquals(
            "2026-12-03|21:00-07:00",
            BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(
                ruleSet = rs,
                commandType = "unlock",
                issuedAtIso = "2026-12-03T23:55:00Z",
                handledAt = at(4, 0, 5),
            ),
        )
        assertEquals(
            LockState.MODE_NONE,
            BedtimeLockPolicy.effectiveLockMode(
                manualLockMode = LockState.MODE_NONE,
                ruleSet = rs,
                now = handledAt,
                paired = true,
                consentPaused = false,
                setupIncomplete = false,
                suppressedWindowId = suppressedByUnlock,
            ),
        )
    }

    @Test
    fun `wiring keeps LockActivity, CommandDispatcher, DeviceUnlinker, and AccessibilityMonitorService connected`() {
        val lockActivity = sourceFile("app/src/main/java/com/familyshield/agent/commands/LockActivity.kt")
        val dispatcher = sourceFile("app/src/main/java/com/familyshield/agent/commands/CommandDispatcher.kt")
        val poller = sourceFile("app/src/main/java/com/familyshield/agent/commands/CommandPoller.kt")
        val locationSvc = sourceFile("app/src/main/java/com/familyshield/agent/services/LocationService.kt")
        val unlinker = sourceFile("app/src/main/java/com/familyshield/agent/network/DeviceUnlinker.kt")
        val service = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")

        assertTrue("LockActivity must declare MODE_BEDTIME", lockActivity.contains("const val MODE_BEDTIME"))
        assertTrue("LockActivity must show bedtime title/subtitle", lockActivity.contains("R.string.c02_reason_bedtime") && lockActivity.contains("R.string.c02_subtitle_bedtime"))
        assertTrue("LockActivity must load alwaysAllowed shortcuts for all locking modes including bedtime", lockActivity.contains("if (!LockEnforcementPolicy.isLockingMode(mode)) return emptyList()"))
        assertTrue("CommandDispatcher.unlock must check bedtimeWindowToSuppressOnUnlock with issuedAtIso", dispatcher.contains("BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(") && dispatcher.contains("BedtimeLockOverrideStore.suppress(context, windowId)"))
        assertTrue("CommandDispatcher must split resume from unlock", dispatcher.contains("\"resume\" -> resume(issuedAtIso)") && dispatcher.contains("\"unlock\" -> unlock(issuedAtIso = issuedAtIso)"))
        val foregroundHost = sourceFile("app/src/main/java/com/familyshield/agent/services/ForegroundCommandHost.kt")
        assertTrue("CommandPoller must forward command.ts", poller.contains("issuedAtIso = command.ts"))
        assertTrue("ForegroundCommandHost must route through CommandPoller", foregroundHost.contains("commandPoller.pollOnceWithCadence("))
        assertTrue("LocationService must register with ForegroundCommandHost", locationSvc.contains("foregroundHost.registerLocationHost("))
        assertTrue("DeviceUnlinker must clear bedtime override on unlink", unlinker.contains("BedtimeLockOverrideStore.clear(context)"))
        assertTrue("AccessibilityMonitorService must resolve effectiveLockMode", service.contains("BedtimeLockOverrideStore.resolveEffectiveMode("))
        assertTrue("AccessibilityMonitorService must schedule bedtime boundary tick", service.contains("scheduleBedtimeBoundaryTick()"))
        assertTrue("AccessibilityMonitorService must handle TIME_CHANGED and TIMEZONE_CHANGED", service.contains("Intent.ACTION_TIME_CHANGED") && service.contains("Intent.ACTION_TIMEZONE_CHANGED"))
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
