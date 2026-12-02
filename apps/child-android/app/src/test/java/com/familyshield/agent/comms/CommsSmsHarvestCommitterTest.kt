package com.familyshield.agent.comms

import com.familyshield.agent.data.db.CommsEventEntity
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1435 (Codex #1457 review): regression tests proving that SMS scan queue admission is durable
 * BEFORE committing the SMS watermark, and that stopping between Insights persistence and scan
 * admission (or after scan admission before watermark commit) recovers cleanly across restarts
 * with zero missed scans and zero duplicate Insights or scan writes.
 */
class CommsSmsHarvestCommitterTest {

    private fun smsRow(rowId: Long, ts: Long, body: String = "you are worthless"): CommsSmsHarvestCommitter.HarvestedSmsRow {
        val candidate = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = rowId,
            smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
            address = "+971501234567",
            rawBody = body,
            timestampMs = ts,
        )
        return CommsSmsHarvestCommitter.HarvestedSmsRow(
            dedupeKey = CommsSmsScanPolicy.occurrenceId(rowId, ts, "+971501234567"),
            event = CommsEventEntity(
                type = "sms",
                number = "+971501234567",
                direction = "incoming",
                bodyPreview = body.take(120),
                timestamp = ts,
            ),
            scanCandidate = candidate,
        )
    }

    @Test
    fun `stopping between Insights persistence and scan admission holds watermark and recovers on restart retry without duplicating Insights`() = runBlocking {
        // Mutant: advancing KEY_SMS_WATERMARK before durable scan admission would leave watermark == 5000
        // on failure and permanently skip scanning sms:101 on restart.
        var durableInsightsSeen = emptyList<String>()
        var durableScanSeen = emptyList<String>()
        val insightsTable = mutableListOf<CommsEventEntity>()
        val scanTable = mutableListOf<CommsSmsScanPolicy.ScanCandidate>()
        var watermark = 1000L

        val row = smsRow(rowId = 101L, ts = 5000L)

        // Attempt 1: Insights persists, then scan admission fails (simulating shutdown / Room write failure).
        val first = CommsSmsHarvestCommitter.commit(
            rows = listOf(row),
            watermarkToCommit = 5000L,
            loadInsightsSeen = { durableInsightsSeen },
            saveInsightsSeen = { durableInsightsSeen = it },
            loadScanSeen = { durableScanSeen },
            saveScanSeen = { durableScanSeen = it },
            insertInsights = { insightsTable += it },
            onInsightsInserted = {},
            admitScanDurable = { false },
            commitWatermark = { watermark = it },
        )

        assertFalse("watermark must NOT commit when durable scan admission fails", first.watermarkCommitted)
        assertEquals(1000L, watermark)
        assertEquals(1, insightsTable.size)
        assertEquals(0, scanTable.size)

        // Attempt 2 (after simulated process restart — fresh in-memory state, only durable seen lists survive):
        // harvestSms re-reads the same row because watermark stayed at 1000L.
        val retry = CommsSmsHarvestCommitter.commit(
            rows = listOf(row),
            watermarkToCommit = 5000L,
            loadInsightsSeen = { durableInsightsSeen },
            saveInsightsSeen = { durableInsightsSeen = it },
            loadScanSeen = { durableScanSeen },
            saveScanSeen = { durableScanSeen = it },
            insertInsights = { insightsTable += it },
            onInsightsInserted = {},
            admitScanDurable = { candidate ->
                scanTable += candidate
                true
            },
            commitWatermark = { watermark = it },
        )

        assertTrue("watermark must commit once durable scan admission succeeds", retry.watermarkCommitted)
        assertEquals(5000L, watermark)
        assertEquals("Insights row must NOT be duplicated on retry", 1, insightsTable.size)
        assertEquals("SMS scan must be durably admitted exactly once", 1, scanTable.size)
        assertEquals("sms:101", scanTable[0].occurrenceId)
    }

    @Test
    fun `crash after scan admission and before watermark commit preserves dedupe across restart`() = runBlocking {
        // Mutant: relying solely on in-memory ScanDedupeTracker would re-scan sms:202 after restart.
        var durableInsightsSeen = emptyList<String>()
        var durableScanSeen = emptyList<String>()
        val insightsTable = mutableListOf<CommsEventEntity>()
        val scanTable = mutableListOf<CommsSmsScanPolicy.ScanCandidate>()
        var watermark = 1000L
        val row = smsRow(rowId = 202L, ts = 6000L)

        // Attempt 1: Insights + scan admission both succeed, then watermark commit throws (crash).
        var threw = false
        try {
            CommsSmsHarvestCommitter.commit(
                rows = listOf(row),
                watermarkToCommit = 6000L,
                loadInsightsSeen = { durableInsightsSeen },
                saveInsightsSeen = { durableInsightsSeen = it },
                loadScanSeen = { durableScanSeen },
                saveScanSeen = { durableScanSeen = it },
                insertInsights = { insightsTable += it },
                onInsightsInserted = {},
                admitScanDurable = { candidate ->
                    scanTable += candidate
                    true
                },
                commitWatermark = { throw IllegalStateException("simulated crash before watermark write") },
            )
        } catch (_: IllegalStateException) {
            threw = true
        }
        assertTrue(threw)
        assertEquals(1000L, watermark)
        assertEquals(1, insightsTable.size)
        assertEquals(1, scanTable.size)

        // Attempt 2 (after restart): re-reading the same row commits watermark with zero duplicates.
        val retry = CommsSmsHarvestCommitter.commit(
            rows = listOf(row),
            watermarkToCommit = 6000L,
            loadInsightsSeen = { durableInsightsSeen },
            saveInsightsSeen = { durableInsightsSeen = it },
            loadScanSeen = { durableScanSeen },
            saveScanSeen = { durableScanSeen = it },
            insertInsights = { insightsTable += it },
            onInsightsInserted = {},
            admitScanDurable = { candidate ->
                scanTable += candidate
                true
            },
            commitWatermark = { watermark = it },
        )

        assertTrue(retry.watermarkCommitted)
        assertEquals(6000L, watermark)
        assertEquals(1, insightsTable.size)
        assertEquals(1, scanTable.size)
    }

    @Test
    fun `commits scan admission before watermark on happy path`() = runBlocking {
        val steps = mutableListOf<String>()
        var insightsSeen = emptyList<String>()
        var scanSeen = emptyList<String>()
        val row = smsRow(rowId = 303L, ts = 7000L)

        val outcome = CommsSmsHarvestCommitter.commit(
            rows = listOf(row),
            watermarkToCommit = 7000L,
            loadInsightsSeen = { insightsSeen },
            saveInsightsSeen = { insightsSeen = it },
            loadScanSeen = { scanSeen },
            saveScanSeen = { scanSeen = it },
            insertInsights = { steps += "insights" },
            onInsightsInserted = {},
            admitScanDurable = { steps += "scan"; true },
            commitWatermark = { steps += "watermark" },
        )

        assertTrue(outcome.watermarkCommitted)
        assertEquals(listOf("insights", "scan", "watermark"), steps)
    }
}
