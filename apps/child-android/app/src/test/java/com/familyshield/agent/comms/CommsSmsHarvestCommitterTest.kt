package com.familyshield.agent.comms

import com.familyshield.agent.data.db.CommsEventEntity
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1435 (Codex #1457 reviews 7360235099 & 7361668361):
 * Verifies crash-safe ordering and single-transaction atomic idempotency across Insights
 * persistence, durable SMS scan admission, and watermark advancement.
 */
class CommsSmsHarvestCommitterTest {

    private fun smsRow(id: Long, ts: Long): CommsSmsHarvestCommitter.HarvestedSmsRow {
        val occ = CommsSmsScanPolicy.occurrenceId(id, ts, "+971501234567")
        return CommsSmsHarvestCommitter.HarvestedSmsRow(
            dedupeKey = occ,
            event = CommsEventEntity(
                type = "sms",
                number = "+971501234567",
                direction = "incoming",
                bodyPreview = "harmful sms",
                timestamp = ts,
            ),
            scanCandidate = CommsSmsScanPolicy.ScanCandidate(
                app = CommsSmsScanPolicy.APP_KEY,
                contact = "+971501234567",
                text = "harmful sms",
                source = CommsSmsScanPolicy.SOURCE,
                occurrenceId = occ,
            ),
        )
    }

    @Test
    fun `failure between Insights persistence and scan admission holds watermark and retries without duplicating Insights`() = runBlocking {
        val insightsMarkers = HashSet<String>()
        val scanMarkers = HashSet<String>()
        val insightsRows = mutableListOf<CommsEventEntity>()
        val scanRows = mutableListOf<CommsSmsScanPolicy.ScanCandidate>()
        val unknownContactAlerts = mutableListOf<String>()
        val committedWatermarks = mutableListOf<Long>()
        var failScanOnce = true
        val row = smsRow(42L, 1_700_000_000_000L)

        // First attempt: Insights commits atomically, then durable scan admission fails.
        val first = CommsSmsHarvestCommitter.commit(
            rows = listOf(row),
            watermarkToCommit = 1_700_000_000_000L,
            admitInsightsOnce = { occ, ev ->
                if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true }
            },
            onInsightsInserted = { unknownContactAlerts += it.number },
            admitScanDurable = { candidate ->
                if (failScanOnce) {
                    failScanOnce = false
                    false
                } else {
                    if (scanMarkers.add(candidate.occurrenceId)) scanRows += candidate
                    true
                }
            },
            commitWatermark = { committedWatermarks += it },
        )

        assertFalse("watermark must NOT advance when durable scan admission fails", first.watermarkCommitted)
        assertTrue(committedWatermarks.isEmpty())
        assertEquals(1, insightsRows.size)
        assertEquals(0, scanRows.size)

        // Second attempt (fresh in-memory state): skips duplicate Insights, admits scan once, advances watermark.
        val second = CommsSmsHarvestCommitter.commit(
            rows = listOf(row),
            watermarkToCommit = 1_700_000_000_000L,
            admitInsightsOnce = { occ, ev ->
                if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true }
            },
            onInsightsInserted = { unknownContactAlerts += it.number },
            admitScanDurable = { candidate ->
                if (scanMarkers.add(candidate.occurrenceId)) scanRows += candidate
                true
            },
            commitWatermark = { committedWatermarks += it },
        )

        assertTrue(second.watermarkCommitted)
        assertEquals(listOf(1_700_000_000_000L), committedWatermarks)
        assertEquals("Insights row written exactly once", 1, insightsRows.size)
        assertEquals("unknown-contact alert fired once", 1, unknownContactAlerts.size)
        assertEquals("scan admitted exactly once", 1, scanRows.size)
    }

    @Test
    fun `crash immediately after atomic queue insert before watermark commit retries with zero duplicate rows`() = runBlocking {
        // Codex 7361668361 exact scenario: Insights + queue insert both succeed inside their
        // atomic DB transactions, then watermark commit fails before completion, and a fresh
        // process restarts with empty in-memory state and retries the same harvest.
        val insightsMarkers = HashSet<String>()
        val scanMarkers = HashSet<String>()
        val insightsRows = mutableListOf<CommsEventEntity>()
        val scanRows = mutableListOf<CommsSmsScanPolicy.ScanCandidate>()
        val unknownContactAlerts = mutableListOf<String>()
        val committedWatermarks = mutableListOf<Long>()
        val row = smsRow(99L, 1_700_000_005_000L)

        var crashOnWatermark = true
        val crashed = runCatching {
            CommsSmsHarvestCommitter.commit(
                rows = listOf(row),
                watermarkToCommit = 1_700_000_005_000L,
                admitInsightsOnce = { occ, ev ->
                    if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true }
                },
                onInsightsInserted = { unknownContactAlerts += it.number },
                admitScanDurable = { candidate ->
                    if (scanMarkers.add(candidate.occurrenceId)) scanRows += candidate
                    true
                },
                commitWatermark = {
                    if (crashOnWatermark) {
                        crashOnWatermark = false
                        throw IllegalStateException("simulated crash before watermark commit")
                    }
                    committedWatermarks += it
                },
            )
        }
        assertTrue(crashed.isFailure)
        assertEquals(1, insightsRows.size)
        assertEquals(1, scanRows.size)
        assertTrue(committedWatermarks.isEmpty())

        // Retry with completely fresh in-memory state (only durable SQLite markers survive).
        val retry = CommsSmsHarvestCommitter.commit(
            rows = listOf(row),
            watermarkToCommit = 1_700_000_005_000L,
            admitInsightsOnce = { occ, ev ->
                if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true }
            },
            onInsightsInserted = { unknownContactAlerts += it.number },
            admitScanDurable = { candidate ->
                if (scanMarkers.add(candidate.occurrenceId)) scanRows += candidate
                true
            },
            commitWatermark = { committedWatermarks += it },
        )

        assertTrue(retry.watermarkCommitted)
        assertEquals(listOf(1_700_000_005_000L), committedWatermarks)
        assertEquals("zero duplicate Insights rows", 1, insightsRows.size)
        assertEquals("zero duplicate unknown-contact alerts", 1, unknownContactAlerts.size)
        assertEquals("zero duplicate pending_scans rows", 1, scanRows.size)
    }

    @Test
    fun `empty harvest still advances non-zero watermark cleanly`() = runBlocking {
        val committed = mutableListOf<Long>()
        val outcome = CommsSmsHarvestCommitter.commit(
            rows = emptyList(),
            watermarkToCommit = 1_700_000_010_000L,
            admitInsightsOnce = { _, _ -> true },
            onInsightsInserted = {},
            admitScanDurable = { true },
            commitWatermark = { committed += it },
        )
        assertTrue(outcome.watermarkCommitted)
        assertEquals(listOf(1_700_000_010_000L), committed)
    }
}
