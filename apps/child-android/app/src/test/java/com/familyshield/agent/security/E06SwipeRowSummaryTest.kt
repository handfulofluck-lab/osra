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
}
