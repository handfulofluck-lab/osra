package com.familyshield.agent.escape

import androidx.test.ext.junit.runners.AndroidJUnit4
import com.familyshield.agent.enforcement.BlockActivity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #2453 (8148193115): pins the diagnostic formatter that names which app was blocked and when the
 * block began if an unexpected [BlockActivity] interrupts a test that blocks nothing.
 *
 * Mutant: omit `packageId`, `reason`, or `began` timestamp/offset from `UnexpectedBlockReport.format`,
 * or drop `rulesVersion=null` -> this test fails.
 */
@RunWith(AndroidJUnit4::class)
class UnexpectedBlockReportTest {

    @Test
    fun noBlockReportsNoneAndRulesVersion() {
        assertEquals(
            "block=none rulesVersion=1",
            UnexpectedBlockReport.format(emptyList(), testStartedAtMs = 1_700_000_000_000L, rulesVersion = 1),
        )
        assertEquals(
            "block=none rulesVersion=null",
            UnexpectedBlockReport.format(emptyList(), testStartedAtMs = 1_700_000_000_000L, rulesVersion = null),
        )
    }

    @Test
    fun namesBlockedAppReasonAndStartTimeRelativeToTest() {
        val startMs = 1_700_000_000_000L
        val report = UnexpectedBlockReport.format(
            sightings = listOf(
                UnexpectedBlockReport.Sighting(
                    packageId = "com.google.android.deskclock",
                    reason = BlockActivity.REASON_BLOCKED,
                    beganAtMs = startMs + 1_420L,
                    phase = "created",
                ),
            ),
            testStartedAtMs = startMs,
            rulesVersion = null,
        )
        assertTrue("must name the blocked package: $report", "app=com.google.android.deskclock" in report)
        assertTrue("must name the block reason: $report", "reason=blocked" in report)
        assertTrue("must include ISO UTC start time: $report", "began=2023-11-14T22:13:21.420Z (+1420ms)" in report)
        assertTrue("must include phase: $report", "phase=created" in report)
        assertTrue("must include null rulesVersion: $report", "rulesVersion=null" in report)
    }

    @Test
    fun handlesPreexistingNegativeOffsetAndBlankExtras() {
        val startMs = 1_700_000_010_000L
        val report = UnexpectedBlockReport.format(
            sightings = listOf(
                UnexpectedBlockReport.Sighting(
                    packageId = "  ",
                    reason = null,
                    beganAtMs = startMs - 2_500L,
                    phase = "preexisting",
                ),
            ),
            testStartedAtMs = startMs,
            rulesVersion = 3,
        )
        assertTrue("blank package falls back to unknown: $report", "app=unknown" in report)
        assertTrue("null reason falls back to unknown: $report", "reason=unknown" in report)
        assertTrue("negative offset is preserved: $report", "(-2500ms)" in report)
        assertTrue("rulesVersion is preserved: $report", "rulesVersion=3" in report)
    }
}
