package com.familyshield.agent.security

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.zip.CRC32

/**
 * Unit tests for [E06SwipeRowSummary] and the swipe-probe wiring in AccessibilityMonitorService.
 *
 * Mutants:
 * - Counting `panelOpened=false` as `MEASURED_PASS` instead of `NOT_MEASURED` ->
 *   `notMeasuredAttemptsAreCountedSeparatelyAndNeverInflatePass` fails.
 * - Treating `panelOpenAtEnd=true` or `lockReturned=false` as `MEASURED_PASS` ->
 *   `openPanelOrUnreturnedLockIsAlwaysMeasuredFail` fails.
 * - Allowing `meetsTarget` when `measured < targetMeasured` or `failed > 0` ->
 *   `meetsTargetRequiresFullMeasuredCountAndZeroFailures` fails.
 * - Adding a raw `performGlobalAction(GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE)` call outside
 *   `performShadeDismiss()` in AccessibilityMonitorService ->
 *   `allShadeDismissCallsRouteThroughPerformShadeDismiss` fails.
 */
class E06SwipeRowSummaryTest {

    @Test
    fun notMeasuredAttemptsAreCountedSeparatelyAndNeverInflatePass() {
        val outcome = E06SwipeRowSummary.classifyAttempt(
            panelOpened = false,
            panelOpenAtEnd = false,
            lockReturned = true,
        )
        assertEquals(E06SwipeRowSummary.AttemptOutcome.NOT_MEASURED, outcome)

        val records = listOf(
            E06SwipeRowSummary.RoundRecord(
                attempt = 1,
                measuredIndex = null,
                outcome = outcome,
                firstPostCallHasAction15 = null,
                firstDismissReturned = null,
                dismissCalls = 0,
                panelOpenAtEnd = false,
                lockReturned = true,
                elapsedMs = null,
            ),
            E06SwipeRowSummary.RoundRecord(
                attempt = 2,
                measuredIndex = 1,
                outcome = E06SwipeRowSummary.AttemptOutcome.MEASURED_PASS,
                firstPostCallHasAction15 = true,
                firstDismissReturned = true,
                dismissCalls = 1,
                panelOpenAtEnd = false,
                lockReturned = true,
                elapsedMs = 240L,
            ),
        )
        val agg = E06SwipeRowSummary.aggregate(targetMeasured = 2, records = records)
        assertEquals(2, agg.totalAttempts)
        assertEquals(1, agg.measured)
        assertEquals(1, agg.notMeasured)
        assertEquals(1, agg.passed)
        assertEquals(0, agg.failed)
        assertFalse("not_measured must not satisfy targetMeasured=2", agg.meetsTarget)
    }

    @Test
    fun openPanelOrUnreturnedLockIsAlwaysMeasuredFail() {
        assertEquals(
            E06SwipeRowSummary.AttemptOutcome.MEASURED_FAIL,
            E06SwipeRowSummary.classifyAttempt(
                panelOpened = true,
                panelOpenAtEnd = true,
                lockReturned = true,
            ),
        )
        assertEquals(
            E06SwipeRowSummary.AttemptOutcome.MEASURED_FAIL,
            E06SwipeRowSummary.classifyAttempt(
                panelOpened = true,
                panelOpenAtEnd = false,
                lockReturned = false,
            ),
        )
        assertEquals(
            E06SwipeRowSummary.AttemptOutcome.MEASURED_PASS,
            E06SwipeRowSummary.classifyAttempt(
                panelOpened = true,
                panelOpenAtEnd = false,
                lockReturned = true,
            ),
        )
    }

    @Test
    fun meetsTargetRequiresFullMeasuredCountAndZeroFailures() {
        val passing = (1..20).map { i ->
            E06SwipeRowSummary.RoundRecord(
                attempt = i,
                measuredIndex = i,
                outcome = E06SwipeRowSummary.AttemptOutcome.MEASURED_PASS,
                firstPostCallHasAction15 = true,
                firstDismissReturned = true,
                dismissCalls = 1,
                panelOpenAtEnd = false,
                lockReturned = true,
                elapsedMs = 150L + i * 10L,
            )
        }
        val ok = E06SwipeRowSummary.aggregate(targetMeasured = 20, records = passing)
        assertTrue(ok.meetsTarget)
        assertEquals(20, ok.measured)
        assertEquals(0, ok.notMeasured)
        assertEquals(20, ok.firstAction15True)
        assertEquals(0, ok.firstAction15False)
        assertEquals(20, ok.firstDismissTrue)
        assertEquals(0, ok.panelOpenAtEndCount)
        assertEquals(160L, ok.minElapsedMs)
        assertEquals(350L, ok.maxElapsedMs)

        val line = E06SwipeRowSummary.formatSummaryLine(ok)
        val body = line.substringBefore(" crc=")
        val crcHex = line.substringAfter(" crc=")
        val expected = CRC32().apply { update(body.toByteArray(Charsets.UTF_8)) }.value
            .toString(16).padStart(8, '0')
        assertEquals(expected, crcHex)

        val withOneFail = passing.dropLast(1) + passing.last().copy(
            outcome = E06SwipeRowSummary.AttemptOutcome.MEASURED_FAIL,
            firstPostCallHasAction15 = false,
            firstDismissReturned = false,
            panelOpenAtEnd = true,
            lockReturned = false,
        )
        val bad = E06SwipeRowSummary.aggregate(targetMeasured = 20, records = withOneFail)
        assertFalse(bad.meetsTarget)
        assertEquals(1, bad.failed)
        assertEquals(1, bad.firstAction15False)
        assertEquals(1, bad.firstDismissFalse)
        assertEquals(1, bad.panelOpenAtEndCount)
    }

    @Test
    fun shadeVisibleWindowDumpDetectsNotificationShade() {
        val openDump = """
            Window #0 Window{abc123 u0 NotificationShade}:
            Window #1 Window{def456 u0 com.osratech.child/com.familyshield.agent.commands.LockActivity}:
        """.trimIndent()
        val closedDump = """
            Window #0 Window{def456 u0 com.osratech.child/com.familyshield.agent.commands.LockActivity}:
            Window #1 Window{7890ab u0 StatusBar}:
        """.trimIndent()
        assertEquals(true, E06SwipeRowSummary.isShadeVisibleInWindowDump(openDump))
        assertEquals(false, E06SwipeRowSummary.isShadeVisibleInWindowDump(closedDump))
        assertEquals(null, E06SwipeRowSummary.isShadeVisibleInWindowDump(""))

        assertEquals(
            E06SwipeRowSummary.FocusBucket.LOCK_ACTIVITY,
            E06SwipeRowSummary.classifyFocusFromWindowDump(
                "mCurrentFocus=Window{123 u0 com.osratech.child/com.familyshield.agent.commands.LockActivity}",
                ownPackage = "com.osratech.child",
            ),
        )
        assertEquals(
            E06SwipeRowSummary.FocusBucket.SYSTEMUI_SHADE,
            E06SwipeRowSummary.classifyFocusFromWindowDump(
                "mCurrentFocus=Window{123 u0 NotificationShade}",
                ownPackage = "com.osratech.child",
            ),
        )
        assertEquals(
            E06SwipeRowSummary.FocusBucket.OWN_APP_OTHER,
            E06SwipeRowSummary.classifyFocusFromWindowDump(
                "mCurrentFocus=Window{123 u0 com.osratech.child/com.familyshield.agent.sos.SosActivity}",
                ownPackage = "com.osratech.child",
            ),
        )
    }

    @Test
    fun allShadeDismissCallsRouteThroughPerformShadeDismiss() {
        val candidates = listOf(
            File("src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt"),
            File("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt"),
        )
        val source = candidates.firstOrNull { it.isFile }?.readText()
            ?: error("Could not locate AccessibilityMonitorService.kt from ${File(".").absolutePath}")

        val rawDismissCalls = Regex("""performGlobalAction\(\s*GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE\s*\)""")
            .findAll(source)
            .count()
        assertEquals(
            "Only performShadeDismiss() may invoke performGlobalAction(GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE)",
            1,
            rawDismissCalls,
        )
        assertTrue(
            "AccessibilityMonitorService must define performShadeDismiss()",
            source.contains("private fun performShadeDismiss(): Boolean"),
        )
    }

    /**
     * Mutants:
     * - Merging LAUNCHER or SYSTEM_DIALOG into OTHER_APP -> `focusAndFocusedAppClassifyLauncherAndSystemDialog` fails.
     * - Treating `LOCK_AWAY_AT_10S` as passing when Lock was briefly present at 1s ->
     *   `burstClassificationDistinguishesOnTimeLateAndAwayAt10s` fails.
     * - Skipping CRC32 or counting `allLockedAt10s=true` when `lockAwayAt10s > 0` ->
     *   `burstAggregateAndCrcSummaryTrackPerSizeFailures` fails.
     */
    @Test
    fun focusAndFocusedAppClassifyLauncherAndSystemDialog() {
        val launcherDump = """
            mCurrentFocus=Window{a1 u0 com.google.android.apps.nexuslauncher/com.google.android.apps.nexuslauncher.NexusLauncherActivity}
            mFocusedApp=ActivityRecord{b2 u0 com.google.android.apps.nexuslauncher/.NexusLauncherActivity t1}
        """.trimIndent()
        assertEquals(
            E06SwipeRowSummary.FocusBucket.LAUNCHER,
            E06SwipeRowSummary.classifyFocusFromWindowDump(launcherDump, "com.osratech.child"),
        )
        assertEquals(
            E06SwipeRowSummary.FocusBucket.LAUNCHER,
            E06SwipeRowSummary.classifyFocusedAppFromWindowDump(launcherDump, "com.osratech.child"),
        )

        val anrDump = "mCurrentFocus=Window{c3 u0 Application Not Responding: com.android.systemui}"
        assertEquals(
            E06SwipeRowSummary.FocusBucket.SYSTEM_DIALOG,
            E06SwipeRowSummary.classifyFocusFromWindowDump(anrDump, "com.osratech.child"),
        )

        val visibleDump = """
            Window #0 Window{def456 u0 com.osratech.child/com.familyshield.agent.commands.LockActivity}:
            Window #1 Window{7890ab u0 StatusBar}:
        """.trimIndent()
        assertEquals(true, E06SwipeRowSummary.isLockVisibleInWindowDump(visibleDump, "com.osratech.child"))
        assertEquals(
            false,
            E06SwipeRowSummary.isLockVisibleInWindowDump(
                "Window #0 Window{111 u0 com.google.android.apps.nexuslauncher/.NexusLauncherActivity}:",
                "com.osratech.child",
            ),
        )
    }

    @Test
    fun burstClassificationDistinguishesOnTimeLateAndAwayAt10s() {
        fun locked(sec: Int) = E06SwipeRowSummary.BurstCheckpoint(
            sec = sec,
            focus = E06SwipeRowSummary.FocusBucket.LOCK_ACTIVITY,
            focusedApp = E06SwipeRowSummary.FocusBucket.LOCK_ACTIVITY,
            panelOpen = false,
            lockVisible = true,
            lockFocus = true,
            lockShowing = true,
            lockActive = true,
        )
        fun shade(sec: Int) = E06SwipeRowSummary.BurstCheckpoint(
            sec = sec,
            focus = E06SwipeRowSummary.FocusBucket.SYSTEMUI_SHADE,
            focusedApp = E06SwipeRowSummary.FocusBucket.LOCK_ACTIVITY,
            panelOpen = true,
            lockVisible = true,
            lockFocus = false,
            lockShowing = true,
            lockActive = true,
        )
        fun launcher(sec: Int) = E06SwipeRowSummary.BurstCheckpoint(
            sec = sec,
            focus = E06SwipeRowSummary.FocusBucket.LAUNCHER,
            focusedApp = E06SwipeRowSummary.FocusBucket.LAUNCHER,
            panelOpen = false,
            lockVisible = false,
            lockFocus = false,
            lockShowing = false,
            lockActive = true,
        )

        assertEquals(
            E06SwipeRowSummary.BurstOutcome.LOCK_BY_1S,
            E06SwipeRowSummary.classifyBurstOutcome(locked(1), locked(3), locked(10)),
        )
        assertEquals(
            E06SwipeRowSummary.BurstOutcome.LOCK_BY_3S,
            E06SwipeRowSummary.classifyBurstOutcome(shade(1), locked(3), locked(10)),
        )
        assertEquals(
            E06SwipeRowSummary.BurstOutcome.LOCK_BY_10S,
            E06SwipeRowSummary.classifyBurstOutcome(shade(1), shade(3), locked(10)),
        )
        // Lock briefly present at 1s/3s but lost by 10s must still classify as LOCK_AWAY_AT_10S.
        assertEquals(
            E06SwipeRowSummary.BurstOutcome.LOCK_AWAY_AT_10S,
            E06SwipeRowSummary.classifyBurstOutcome(locked(1), locked(3), launcher(10)),
        )
    }

    @Test
    fun burstAggregateAndCrcSummaryTrackPerSizeFailures() {
        val okCp1 = E06SwipeRowSummary.BurstCheckpoint(
            1, E06SwipeRowSummary.FocusBucket.LOCK_ACTIVITY, E06SwipeRowSummary.FocusBucket.LOCK_ACTIVITY,
            false, true, true, true, true,
        )
        val okCp3 = okCp1.copy(sec = 3)
        val okCp10 = okCp1.copy(sec = 10)
        val awayCp10 = E06SwipeRowSummary.BurstCheckpoint(
            10, E06SwipeRowSummary.FocusBucket.LAUNCHER, E06SwipeRowSummary.FocusBucket.LAUNCHER,
            false, false, false, false, true,
        )

        val records = listOf(
            E06SwipeRowSummary.BurstRoundRecord(
                burstSize = 2, round = 1, outcome = E06SwipeRowSummary.BurstOutcome.LOCK_BY_1S,
                at1s = okCp1, at3s = okCp3, at10s = okCp10,
                firstPostCallHasAction15 = true, firstDismissReturned = true, dismissCalls = 4,
            ),
            E06SwipeRowSummary.BurstRoundRecord(
                burstSize = 5, round = 1, outcome = E06SwipeRowSummary.BurstOutcome.LOCK_AWAY_AT_10S,
                at1s = okCp1, at3s = okCp3, at10s = awayCp10,
                firstPostCallHasAction15 = true, firstDismissReturned = true, dismissCalls = 11,
            ),
        )
        val agg = E06SwipeRowSummary.aggregateBurst(roundsPerSize = 1, records = records)
        assertFalse(agg.allLockedAt10s)
        assertEquals(1, agg.lockBy1s)
        assertEquals(1, agg.lockAwayAt10s)
        assertEquals(0, agg.burst2AwayAt10s)
        assertEquals(1, agg.burst5AwayAt10s)

        val line = E06SwipeRowSummary.formatBurstSummaryLine(agg)
        val body = line.substringBefore(" crc=")
        val crcHex = line.substringAfter(" crc=")
        val expected = CRC32().apply { update(body.toByteArray(Charsets.UTF_8)) }.value
            .toString(16).padStart(8, '0')
        assertEquals(expected, crcHex)
    }
}
