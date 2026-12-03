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

    @Test
    fun `batch exceeding 500-marker retention never prunes before watermark commit and admits zero duplicates on retry (Codex 7364846358)`() = runBlocking {
        // Mutant: pruning markers inside insertSmsOnce/insertOnce drops row #1 after row #501 and duplicates it on crash retry.
        val insightsMarkers = LinkedHashSet<String>()
        val scanMarkers = LinkedHashSet<String>()
        val insightsRows = mutableListOf<CommsEventEntity>()
        val scanRows = mutableListOf<CommsSmsScanPolicy.ScanCandidate>()
        var pruneCalls = 0
        var failWatermarkOnce = true
        val rows = (1L..505L).map { idx ->
            val occ = CommsSmsScanPolicy.occurrenceId(idx, 1_700_000_000_000L + idx, "+971501234567", "msg-$idx")
            CommsSmsHarvestCommitter.HarvestedSmsRow(
                dedupeKey = occ,
                event = CommsEventEntity(
                    type = "sms",
                    number = "+971501234567",
                    direction = "incoming",
                    bodyPreview = "msg-$idx",
                    timestamp = 1_700_000_000_000L + idx,
                ),
                scanCandidate = CommsSmsScanPolicy.ScanCandidate(
                    app = CommsSmsScanPolicy.APP_KEY,
                    contact = "+971501234567",
                    text = "msg-$idx",
                    source = CommsSmsScanPolicy.SOURCE,
                    occurrenceId = occ,
                ),
            )
        }
        val prune = suspend {
            pruneCalls += 1
            while (insightsMarkers.size > CommsSmsHarvestCommitter.DEFAULT_MARKER_RETENTION) {
                insightsMarkers.remove(insightsMarkers.first())
            }
            while (scanMarkers.size > CommsSmsHarvestCommitter.DEFAULT_MARKER_RETENTION) {
                scanMarkers.remove(scanMarkers.first())
            }
        }

        // First attempt admits all 505 rows, then crashes right before watermark commit.
        val crashed = runCatching {
            CommsSmsHarvestCommitter.commit(
                rows = rows,
                watermarkToCommit = 1_700_000_000_505L,
                admitInsightsOnce = { occ, ev -> if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true } },
                onInsightsInserted = {},
                admitScanDurable = { c -> if (scanMarkers.add(c.occurrenceId)) scanRows += c; true },
                commitWatermark = {
                    if (failWatermarkOnce) {
                        failWatermarkOnce = false
                        throw IllegalStateException("crash before watermark")
                    }
                },
                pruneCommittedMarkers = prune,
            )
        }
        assertTrue(crashed.isFailure)
        assertEquals("must NOT prune before watermark commits", 0, pruneCalls)
        assertEquals(505, insightsMarkers.size)
        assertEquals(505, scanMarkers.size)

        // Retry after crash: zero duplicates across all 505 rows, then watermark commits and pruning runs once.
        val retry = CommsSmsHarvestCommitter.commit(
            rows = rows,
            watermarkToCommit = 1_700_000_000_505L,
            admitInsightsOnce = { occ, ev -> if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true } },
            onInsightsInserted = {},
            admitScanDurable = { c -> if (scanMarkers.add(c.occurrenceId)) scanRows += c; true },
            commitWatermark = {},
            pruneCommittedMarkers = prune,
        )
        assertTrue(retry.watermarkCommitted)
        assertEquals("zero duplicate Insights rows across 505-row retry", 505, insightsRows.size)
        assertEquals("zero duplicate scan rows across 505-row retry", 505, scanRows.size)
        assertEquals("pruned once after watermark committed", 1, pruneCalls)
        assertEquals(CommsSmsHarvestCommitter.DEFAULT_MARKER_RETENTION, insightsMarkers.size)
        assertEquals(CommsSmsHarvestCommitter.DEFAULT_MARKER_RETENTION, scanMarkers.size)
    }

    @Test
    fun `reused SMS rowId with a different message admits both Insights and scan rows (Ahmed osra-security#113 Finding 2)`() = runBlocking {
        val insightsMarkers = HashSet<String>()
        val scanMarkers = HashSet<String>()
        val insightsRows = mutableListOf<CommsEventEntity>()
        val scanRows = mutableListOf<CommsSmsScanPolicy.ScanCandidate>()
        val firstOcc = CommsSmsScanPolicy.occurrenceId(10L, 1_700_000_001_000L, "+971501234567", "first text")
        val secondOcc = CommsSmsScanPolicy.occurrenceId(10L, 1_700_000_002_000L, "+971501234567", "second text")
        val rowA = CommsSmsHarvestCommitter.HarvestedSmsRow(
            dedupeKey = firstOcc,
            event = CommsEventEntity(type = "sms", number = "+971501234567", direction = "incoming", bodyPreview = "first text", timestamp = 1_700_000_001_000L),
            scanCandidate = CommsSmsScanPolicy.ScanCandidate("sms", "+971501234567", "first text", "sms", firstOcc),
        )
        val rowB = CommsSmsHarvestCommitter.HarvestedSmsRow(
            dedupeKey = secondOcc,
            event = CommsEventEntity(type = "sms", number = "+971501234567", direction = "incoming", bodyPreview = "second text", timestamp = 1_700_000_002_000L),
            scanCandidate = CommsSmsScanPolicy.ScanCandidate("sms", "+971501234567", "second text", "sms", secondOcc),
        )
        CommsSmsHarvestCommitter.commit(
            rows = listOf(rowA),
            watermarkToCommit = 1_700_000_001_000L,
            admitInsightsOnce = { occ, ev -> if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true } },
            onInsightsInserted = {},
            admitScanDurable = { c -> if (scanMarkers.add(c.occurrenceId)) scanRows += c; true },
            commitWatermark = {},
        )
        CommsSmsHarvestCommitter.commit(
            rows = listOf(rowB),
            watermarkToCommit = 1_700_000_002_000L,
            admitInsightsOnce = { occ, ev -> if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true } },
            onInsightsInserted = {},
            admitScanDurable = { c -> if (scanMarkers.add(c.occurrenceId)) scanRows += c; true },
            commitWatermark = {},
        )
        assertEquals("both messages admitted to Insights despite reused rowId", 2, insightsRows.size)
        assertEquals("both messages admitted to Scan despite reused rowId", 2, scanRows.size)
    }

    @Test
    fun `effectiveWatermark holds before recent pending OUTBOX rows and releases after hold window`() {
        val now = 1_700_000_100_000L
        // Pending OUTBOX at now - 5s holds watermark at ts - 1 so transition to SENT is not skipped.
        val pendingTs = now - 5_000L
        val held = CommsSmsHarvestCommitter.effectiveWatermark(
            newestCompletedTs = now - 1_000L,
            earliestPendingOutboundTs = pendingTs,
            previousWatermark = now - 60_000L,
            nowMs = now,
        )
        assertEquals(pendingTs - 1L, held)

        // Stuck OUTBOX older than 10 minutes must not block watermark advancement indefinitely.
        val stalePendingTs = now - CommsSmsScanPolicy.PENDING_OUTBOX_HOLD_MS - 1_000L
        val released = CommsSmsHarvestCommitter.effectiveWatermark(
            newestCompletedTs = now - 1_000L,
            earliestPendingOutboundTs = stalePendingTs,
            previousWatermark = now - 60_000L,
            nowMs = now,
        )
        assertEquals(now - 1_000L, released)
    }
}
