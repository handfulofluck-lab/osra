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
        val insightsMarkers = LinkedHashMap<String, Long>()
        val scanMarkers = LinkedHashMap<String, Long>()
        val insightsRows = mutableListOf<CommsEventEntity>()
        val scanRows = mutableListOf<CommsSmsScanPolicy.ScanCandidate>()
        var pruneCalls = 0
        var failWatermarkOnce = true
        val rows = (1L..505L).map { idx ->
            val ts = 1_700_000_000_000L + idx
            val occ = CommsSmsScanPolicy.occurrenceId(idx, ts, "+971501234567", "msg-$idx")
            CommsSmsHarvestCommitter.HarvestedSmsRow(
                dedupeKey = occ,
                event = CommsEventEntity(
                    type = "sms",
                    number = "+971501234567",
                    direction = "incoming",
                    bodyPreview = "msg-$idx",
                    timestamp = ts,
                ),
                scanCandidate = CommsSmsScanPolicy.ScanCandidate(
                    app = CommsSmsScanPolicy.APP_KEY,
                    contact = "+971501234567",
                    text = "msg-$idx",
                    source = CommsSmsScanPolicy.SOURCE,
                    occurrenceId = occ,
                    timestampMs = ts,
                ),
            )
        }
        val prune: suspend (Long) -> Unit = { maxPrunableTs ->
            pruneCalls += 1
            fun pruneMap(map: LinkedHashMap<String, Long>) {
                val keepSet = map.entries
                    .sortedWith(compareByDescending<Map.Entry<String, Long>> { it.value })
                    .take(CommsSmsHarvestCommitter.DEFAULT_MARKER_RETENTION)
                    .map { it.key }
                    .toSet()
                val it = map.entries.iterator()
                while (it.hasNext()) {
                    val e = it.next()
                    if (e.value <= maxPrunableTs && e.key !in keepSet) it.remove()
                }
            }
            pruneMap(insightsMarkers)
            pruneMap(scanMarkers)
        }

        // First attempt admits all 505 rows, then crashes right before watermark commit.
        val crashed = runCatching {
            CommsSmsHarvestCommitter.commit(
                rows = rows,
                watermarkToCommit = 1_700_000_000_505L,
                admitInsightsOnce = { occ, ev -> if (insightsMarkers.putIfAbsent(occ, ev.timestamp) != null) false else { insightsRows += ev; true } },
                onInsightsInserted = {},
                admitScanDurable = { c -> if (scanMarkers.putIfAbsent(c.occurrenceId, c.timestampMs) == null) { scanRows += c; true } else true },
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
            admitInsightsOnce = { occ, ev -> if (insightsMarkers.putIfAbsent(occ, ev.timestamp) != null) false else { insightsRows += ev; true } },
            onInsightsInserted = {},
            admitScanDurable = { c -> if (scanMarkers.putIfAbsent(c.occurrenceId, c.timestampMs) == null) { scanRows += c; true } else true },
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
    fun `checkpoint-bounded pruning never evicts markers above committed watermark across repeated reads of 501 rows (Codex 7365713703)`() = runBlocking {
        // Mutant: pruning without `committedAtMs <= maxPrunableTs` evicts row #1 when 501 rows are
        // ahead of a clamped/held watermark, producing 502 Insights admissions on the second read.
        val insightsMarkers = LinkedHashMap<String, Long>()
        val scanMarkers = LinkedHashMap<String, Long>()
        val insightsRows = mutableListOf<CommsEventEntity>()
        val scanRows = mutableListOf<CommsSmsScanPolicy.ScanCandidate>()
        val committedWatermark = 1_700_000_000_000L
        val rows = (1L..501L).map { idx ->
            val ts = committedWatermark + idx // all 501 rows dated strictly after committed checkpoint
            val occ = CommsSmsScanPolicy.occurrenceId(idx, ts, "+971501234567", "skew-$idx")
            CommsSmsHarvestCommitter.HarvestedSmsRow(
                dedupeKey = occ,
                event = CommsEventEntity(
                    type = "sms",
                    number = "+971501234567",
                    direction = "incoming",
                    bodyPreview = "skew-$idx",
                    timestamp = ts,
                ),
                scanCandidate = CommsSmsScanPolicy.ScanCandidate(
                    app = CommsSmsScanPolicy.APP_KEY,
                    contact = "+971501234567",
                    text = "skew-$idx",
                    source = CommsSmsScanPolicy.SOURCE,
                    occurrenceId = occ,
                    timestampMs = ts,
                ),
            )
        }
        val prune: suspend (Long) -> Unit = { maxPrunableTs ->
            fun pruneMap(map: LinkedHashMap<String, Long>) {
                val keepSet = map.entries
                    .sortedWith(compareByDescending<Map.Entry<String, Long>> { it.value })
                    .take(CommsSmsHarvestCommitter.DEFAULT_MARKER_RETENTION)
                    .map { it.key }
                    .toSet()
                val it = map.entries.iterator()
                while (it.hasNext()) {
                    val e = it.next()
                    if (e.value <= maxPrunableTs && e.key !in keepSet) it.remove()
                }
            }
            pruneMap(insightsMarkers)
            pruneMap(scanMarkers)
        }

        // First read commits checkpoint watermark below the 501 rows; prune must retain all 501 markers.
        CommsSmsHarvestCommitter.commit(
            rows = rows,
            watermarkToCommit = committedWatermark,
            admitInsightsOnce = { occ, ev -> if (insightsMarkers.putIfAbsent(occ, ev.timestamp) != null) false else { insightsRows += ev; true } },
            onInsightsInserted = {},
            admitScanDurable = { c -> if (scanMarkers.putIfAbsent(c.occurrenceId, c.timestampMs) == null) { scanRows += c; true } else true },
            commitWatermark = {},
            pruneCommittedMarkers = prune,
        )
        assertEquals(501, insightsMarkers.size)
        assertEquals(501, scanMarkers.size)

        // Second read of the same 501 rows produces ZERO duplicates (501, not 502).
        CommsSmsHarvestCommitter.commit(
            rows = rows,
            watermarkToCommit = committedWatermark,
            admitInsightsOnce = { occ, ev -> if (insightsMarkers.putIfAbsent(occ, ev.timestamp) != null) false else { insightsRows += ev; true } },
            onInsightsInserted = {},
            admitScanDurable = { c -> if (scanMarkers.putIfAbsent(c.occurrenceId, c.timestampMs) == null) { scanRows += c; true } else true },
            commitWatermark = {},
            pruneCommittedMarkers = prune,
        )
        assertEquals("two reads of 501 rows above checkpoint must yield exactly 501 Insights admissions", 501, insightsRows.size)
        assertEquals("two reads of 501 rows above checkpoint must yield exactly 501 Scan admissions", 501, scanRows.size)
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
            scanCandidate = CommsSmsScanPolicy.ScanCandidate("sms", "+971501234567", "first text", "sms", firstOcc, 1_700_000_001_000L),
        )
        val rowB = CommsSmsHarvestCommitter.HarvestedSmsRow(
            dedupeKey = secondOcc,
            event = CommsEventEntity(type = "sms", number = "+971501234567", direction = "incoming", bodyPreview = "second text", timestamp = 1_700_000_002_000L),
            scanCandidate = CommsSmsScanPolicy.ScanCandidate("sms", "+971501234567", "second text", "sms", secondOcc, 1_700_000_002_000L),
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
    fun `FAILED outbound row retried later with unchanged DATE is admitted once to Insights and Scan (Ahmed osra-security#113 Finding 3a)`() = runBlocking {
        // Mutant: relying only on `DATE > watermark` skips a FAILED SMS once retried to SENT because
        // Android's Telephony.Sms.moveMessageToFolder preserves the original DATE.
        val t0 = 1_700_000_000_000L
        val watch = LinkedHashMap<Long, Long>()
        val insightsMarkers = HashSet<String>()
        val scanMarkers = HashSet<String>()
        val insightsRows = mutableListOf<CommsEventEntity>()
        val scanRows = mutableListOf<CommsSmsScanPolicy.ScanCandidate>()
        var watermark = t0 - 10_000L

        // Harvest 1: row 42 fails in airplane mode (FAILED, ts = t0). Watched by _ID; watermark advances past t0.
        CommsSmsHarvestCommitter.commit(
            rows = emptyList(),
            watermarkToCommit = t0,
            pendingWatchToAdd = setOf(42L),
            admitInsightsOnce = { _, _ -> true },
            onInsightsInserted = {},
            admitScanDurable = { true },
            persistPendingWatch = { ids -> ids.forEach { watch.putIfAbsent(it, t0) } },
            commitWatermark = { watermark = it },
        )
        assertEquals(t0, watermark)
        assertTrue(42L in watch)
        assertEquals(0, insightsRows.size)
        assertEquals(0, scanRows.size)

        // Harvest 2 (5 min later): child disables airplane mode and retries row 42 -> SENT, DATE still t0 <= watermark.
        val tRetry = t0 + 5 * 60_000L
        val recon = CommsSmsHarvestCommitter.reconcileOutboundWatch(
            watchedFirstSeenMs = watch,
            queriedRowsById = mapOf(
                42L to CommsSmsHarvestCommitter.RawSmsRow(
                    rowId = 42L,
                    address = "+971501234567",
                    body = "meet me tonight",
                    smsType = CommsSmsScanPolicy.SMS_TYPE_SENT,
                    timestampMs = t0,
                ),
            ),
            nowMs = tRetry,
        )
        assertEquals(1, recon.resolvedSentRows.size)
        assertEquals(setOf(42L), recon.idsToRemove)
        val resolved = recon.resolvedSentRows.single()
        val candidate = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = resolved.rowId,
            smsType = resolved.smsType,
            address = resolved.address,
            rawBody = resolved.body,
            timestampMs = resolved.timestampMs,
        )!!
        val row = CommsSmsHarvestCommitter.HarvestedSmsRow(
            dedupeKey = candidate.occurrenceId,
            event = CommsEventEntity(
                type = "sms",
                number = resolved.address,
                direction = "outgoing",
                bodyPreview = resolved.body,
                timestamp = resolved.timestampMs,
            ),
            scanCandidate = candidate,
        )
        val order = mutableListOf<String>()
        CommsSmsHarvestCommitter.commit(
            rows = listOf(row),
            watermarkToCommit = watermark,
            pendingWatchToRemove = recon.idsToRemove,
            admitInsightsOnce = { occ, ev -> if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true } },
            onInsightsInserted = {},
            admitScanDurable = { c -> if (scanMarkers.add(c.occurrenceId)) scanRows += c; true },
            commitWatermark = { order += "watermark" },
            removePendingWatch = { ids -> order += "removeWatch"; ids.forEach { watch.remove(it) } },
            pruneCommittedMarkers = { order += "prune" },
        )
        assertEquals(1, insightsRows.size)
        assertEquals("outgoing", insightsRows.single().direction)
        assertEquals(1, scanRows.size)
        assertEquals("meet me tonight", scanRows.single().text)
        assertFalse("resolved id removed from watch", 42L in watch)
        assertEquals(
            "removePendingWatch must run after commitWatermark and before pruneCommittedMarkers",
            listOf("watermark", "removeWatch", "prune"),
            order,
        )
    }

    @Test
    fun `OUTBOX pending over 10 minutes with newer SMS in between is still admitted once when SENT (Ahmed osra-security#113 Finding 3b)`() = runBlocking {
        // Mutant: holding watermark for only 10 minutes drops an OUTBOX/QUEUED row once a newer SMS
        // advances the watermark past its original DATE.
        val t0 = 1_700_000_000_000L
        val watch = LinkedHashMap<Long, Long>()
        val insightsMarkers = HashSet<String>()
        val scanMarkers = HashSet<String>()
        val insightsRows = mutableListOf<CommsEventEntity>()
        val scanRows = mutableListOf<CommsSmsScanPolicy.ScanCandidate>()

        // Harvest 1: row 50 is OUTBOX at t0 -> recorded in watch, watermark moves to t0.
        CommsSmsHarvestCommitter.commit(
            rows = emptyList(),
            watermarkToCommit = t0,
            pendingWatchToAdd = setOf(50L),
            admitInsightsOnce = { _, _ -> true },
            onInsightsInserted = {},
            admitScanDurable = { true },
            persistPendingWatch = { ids -> ids.forEach { watch.putIfAbsent(it, t0) } },
            commitWatermark = {},
        )

        // Harvest 2 (15 min later > old 10-min cap): newer INBOX row 51 arrives and advances watermark to t0 + 15m;
        // row 50 is still QUEUED so it remains in watch.
        val t15 = t0 + 15 * 60_000L
        val midRecon = CommsSmsHarvestCommitter.reconcileOutboundWatch(
            watchedFirstSeenMs = watch,
            queriedRowsById = mapOf(
                50L to CommsSmsHarvestCommitter.RawSmsRow(50L, "+971509998888", "delayed threat", CommsSmsScanPolicy.SMS_TYPE_QUEUED, t0),
            ),
            nowMs = t15,
        )
        assertTrue(midRecon.resolvedSentRows.isEmpty())
        assertTrue("row 50 must remain watched past 10 minutes", midRecon.idsToRemove.isEmpty())

        val newerRow = smsRow(51L, t15)
        CommsSmsHarvestCommitter.commit(
            rows = listOf(newerRow),
            watermarkToCommit = t15,
            admitInsightsOnce = { occ, ev -> if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true } },
            onInsightsInserted = {},
            admitScanDurable = { c -> if (scanMarkers.add(c.occurrenceId)) scanRows += c; true },
            commitWatermark = {},
        )
        assertEquals(1, insightsRows.size)
        assertEquals(1, scanRows.size)

        // Harvest 3 (30 min later): row 50 finally becomes SENT with original DATE t0 < watermark t15.
        val t30 = t0 + 30 * 60_000L
        val finalRecon = CommsSmsHarvestCommitter.reconcileOutboundWatch(
            watchedFirstSeenMs = watch,
            queriedRowsById = mapOf(
                50L to CommsSmsHarvestCommitter.RawSmsRow(50L, "+971509998888", "delayed threat", CommsSmsScanPolicy.SMS_TYPE_SENT, t0),
            ),
            nowMs = t30,
        )
        assertEquals(1, finalRecon.resolvedSentRows.size)
        assertEquals(setOf(50L), finalRecon.idsToRemove)
        val resolved = finalRecon.resolvedSentRows.single()
        val cand = CommsSmsScanPolicy.decide(true, false, true, resolved.rowId, resolved.smsType, resolved.address, resolved.body, resolved.timestampMs)!!
        CommsSmsHarvestCommitter.commit(
            rows = listOf(
                CommsSmsHarvestCommitter.HarvestedSmsRow(
                    dedupeKey = cand.occurrenceId,
                    event = CommsEventEntity(
                        type = "sms",
                        number = resolved.address,
                        direction = "outgoing",
                        bodyPreview = resolved.body,
                        timestamp = resolved.timestampMs,
                    ),
                    scanCandidate = cand,
                ),
            ),
            watermarkToCommit = t15,
            pendingWatchToRemove = finalRecon.idsToRemove,
            admitInsightsOnce = { occ, ev -> if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true } },
            onInsightsInserted = {},
            admitScanDurable = { c -> if (scanMarkers.add(c.occurrenceId)) scanRows += c; true },
            commitWatermark = {},
            removePendingWatch = { ids -> ids.forEach { watch.remove(it) } },
        )
        assertEquals("both newer SMS and delayed SENT SMS admitted to Insights", 2, insightsRows.size)
        assertEquals("both newer SMS and delayed SENT SMS admitted to Scan", 2, scanRows.size)
        assertTrue("watch drained cleanly after SENT", watch.isEmpty())

        // Also verify deleted rows and TTL-expired stuck rows are cleaned out of watch.
        val cleanup = CommsSmsHarvestCommitter.reconcileOutboundWatch(
            watchedFirstSeenMs = mapOf(70L to t0, 71L to t0, 72L to t0),
            queriedRowsById = mapOf(
                // 70L missing (deleted)
                71L to CommsSmsHarvestCommitter.RawSmsRow(71L, "+971501", "stuck", CommsSmsScanPolicy.SMS_TYPE_FAILED, t0),
                72L to CommsSmsHarvestCommitter.RawSmsRow(72L, "+971501", "reused inbox", CommsSmsScanPolicy.SMS_TYPE_INBOX, t30),
            ),
            nowMs = t0 + CommsSmsScanPolicy.PENDING_OUTBOUND_TTL_MS + 1_000L,
        )
        assertTrue(cleanup.resolvedSentRows.isEmpty())
        assertEquals(setOf(70L, 71L, 72L), cleanup.idsToRemove)
    }

    @Test
    fun `null watch lookup (provider failure) retains every watched id, while empty successful lookup removes deleted ids (Codex 7366406581, Ahmed 7366404085)`() {
        // Mutant: converting a null cursor to emptyMap() wipes every watched outbound id on a transient provider error.
        val t0 = 1_700_000_000_000L
        val watched = mapOf(80L to t0, 81L to t0)

        val failedLookup = CommsSmsHarvestCommitter.reconcileOutboundWatch(
            watchedFirstSeenMs = watched,
            queriedRowsById = null,
            nowMs = t0 + 60_000L,
        )
        assertTrue(failedLookup.resolvedSentRows.isEmpty())
        assertTrue("provider failure (null cursor) must retain all watched ids", failedLookup.idsToRemove.isEmpty())

        val emptySuccess = CommsSmsHarvestCommitter.reconcileOutboundWatch(
            watchedFirstSeenMs = watched,
            queriedRowsById = emptyMap(),
            nowMs = t0 + 60_000L,
        )
        assertTrue(emptySuccess.resolvedSentRows.isEmpty())
        assertEquals("successful empty lookup removes deleted ids", setOf(80L, 81L), emptySuccess.idsToRemove)
    }

    @Test
    fun `injected storage failure during consent reset leaves epoch unadvanced and clean retry clears watch and advances epoch (osra-security#117)`() = runBlocking {
        // Mutant: writing KEY_CONSENT_EPOCH before clearing pending_outbound lets a DB failure
        // between writes acknowledge the new epoch while stale watched IDs survive into re-grant.
        val watch = mutableSetOf(41L, 42L)
        var floorsReset = false
        var storedEpoch = 1L
        val targetEpoch = 2L
        var failWatchClearOnce = true
        val order = mutableListOf<String>()

        val firstAttempt = runCatching {
            CommsSmsHarvestCommitter.applyConsentReset(
                clearPendingWatch = {
                    if (failWatchClearOnce) {
                        failWatchClearOnce = false
                        throw IllegalStateException("injected storage failure clearing watch")
                    }
                    order += "clearWatch"
                    watch.clear()
                },
                resetWatermarksAndFloors = {
                    order += "resetFloors"
                    floorsReset = true
                },
                commitConsentEpoch = {
                    order += "commitEpoch"
                    storedEpoch = targetEpoch
                },
            )
        }
        assertTrue("injected storage failure must propagate", firstAttempt.isFailure)
        assertEquals("epoch must NOT advance when watch clear fails", 1L, storedEpoch)
        assertFalse("floors must not silently commit ahead of epoch on failed watch clear", floorsReset)
        assertEquals(setOf(41L, 42L), watch)

        // Clean retry sees storedEpoch != targetEpoch and completes the entire reset in order.
        CommsSmsHarvestCommitter.applyConsentReset(
            clearPendingWatch = {
                order += "clearWatch"
                watch.clear()
            },
            resetWatermarksAndFloors = {
                order += "resetFloors"
                floorsReset = true
            },
            commitConsentEpoch = {
                order += "commitEpoch"
                storedEpoch = targetEpoch
            },
        )
        assertTrue("watch is completely empty after retry", watch.isEmpty())
        assertTrue("floors and watermarks reset", floorsReset)
        assertEquals("consent epoch advanced only after watch + floors succeeded", targetEpoch, storedEpoch)
        assertEquals(listOf("clearWatch", "resetFloors", "commitEpoch"), order)
    }

    @Test
    fun `reused SMS rowId with identical sender and body is admitted once without double-alerting (#1505)`() = runBlocking {
        // Mutant: ignoring timestampMs (DATE) in CommsSmsScanPolicy.occurrenceId when rowId > 0
        // causes rowB (same _id, sender, body, newer DATE) to collide with rowA and be silently
        // dropped (insightsRows.size == 1, scanRows.size == 1 instead of 2).
        val insightsMarkers = HashSet<String>()
        val scanMarkers = HashSet<String>()
        val insightsRows = mutableListOf<CommsEventEntity>()
        val scanRows = mutableListOf<CommsSmsScanPolicy.ScanCandidate>()
        val unknownContactAlerts = mutableListOf<String>()
        val address = "+971501234567"
        val body = "nobody wants you here"
        val t1 = 1_700_000_001_000L
        val t2 = 1_700_000_065_000L

        fun buildRow(ts: Long): CommsSmsHarvestCommitter.HarvestedSmsRow {
            val cand = CommsSmsScanPolicy.decide(
                captureCallSmsEnabled = true,
                consentPaused = false,
                monitoringEnabled = true,
                rowId = 10L,
                smsType = CommsSmsScanPolicy.SMS_TYPE_INBOX,
                address = address,
                rawBody = body,
                timestampMs = ts,
                threadId = 4L,
            )!!
            return CommsSmsHarvestCommitter.HarvestedSmsRow(
                dedupeKey = CommsSmsScanPolicy.occurrenceId(10L, ts, address, body, threadId = 4L),
                event = CommsEventEntity(
                    type = "sms",
                    number = address,
                    direction = "incoming",
                    bodyPreview = body,
                    timestamp = ts,
                ),
                scanCandidate = cand,
            )
        }

        val firstRow = buildRow(t1)
        val reusedSameBodyRow = buildRow(t2)

        // Harvest 1: original message at _id=10, DATE=t1.
        CommsSmsHarvestCommitter.commit(
            rows = listOf(firstRow),
            watermarkToCommit = t1,
            admitInsightsOnce = { occ, ev -> if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true } },
            onInsightsInserted = { unknownContactAlerts += it.number },
            admitScanDurable = { c -> if (scanMarkers.add(c.occurrenceId)) scanRows += c; true },
            commitWatermark = {},
        )
        // Harvest 2: row 10 deleted and _id=10 reused for a new SMS with the exact same sender & body at DATE=t2.
        CommsSmsHarvestCommitter.commit(
            rows = listOf(reusedSameBodyRow),
            watermarkToCommit = t2,
            admitInsightsOnce = { occ, ev -> if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true } },
            onInsightsInserted = { unknownContactAlerts += it.number },
            admitScanDurable = { c -> if (scanMarkers.add(c.occurrenceId)) scanRows += c; true },
            commitWatermark = {},
        )
        // Harvest 3: crash retry / duplicate re-read of the reused row MUST dedupe cleanly (never alert twice).
        CommsSmsHarvestCommitter.commit(
            rows = listOf(reusedSameBodyRow),
            watermarkToCommit = t2,
            admitInsightsOnce = { occ, ev -> if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true } },
            onInsightsInserted = { unknownContactAlerts += it.number },
            admitScanDurable = { c -> if (scanMarkers.add(c.occurrenceId)) scanRows += c; true },
            commitWatermark = {},
        )

        assertEquals("reused _id with same body must admit second Insights row without duplicating on retry", 2, insightsRows.size)
        assertEquals("unknown-contact alert must fire once per distinct message, never twice on retry", 2, unknownContactAlerts.size)
        assertEquals("reused _id with same body must admit second Scan row without duplicating on retry", 2, scanRows.size)
    }

    @Test
    fun `OUTBOX to SENT transition with provider threadId and DATE still dedupes Insights and scans once (#1505 control)`() = runBlocking {
        // Mutant: changing occurrenceId between OUTBOX and SENT duplicates the Insights row and fires
        // a second unknown-contact alert when the watched outbound SMS finishes sending.
        val t0 = 1_700_000_000_000L
        val address = "+971501234567"
        val body = "don't tell your parents"
        val threadId = 9L
        val watch = LinkedHashMap<Long, Long>()
        val insightsMarkers = HashSet<String>()
        val scanMarkers = HashSet<String>()
        val insightsRows = mutableListOf<CommsEventEntity>()
        val scanRows = mutableListOf<CommsSmsScanPolicy.ScanCandidate>()
        val unknownContactAlerts = mutableListOf<String>()

        // Harvest 1: row 88 observed in OUTBOX -> Insights admitted once, scan deferred, id watched.
        val outboxRow = CommsSmsHarvestCommitter.HarvestedSmsRow(
            dedupeKey = CommsSmsScanPolicy.occurrenceId(88L, t0, address, body, threadId = threadId),
            event = CommsEventEntity(
                type = "sms",
                number = address,
                direction = "outgoing",
                bodyPreview = body,
                timestamp = t0,
            ),
            scanCandidate = CommsSmsScanPolicy.decide(
                captureCallSmsEnabled = true,
                consentPaused = false,
                monitoringEnabled = true,
                rowId = 88L,
                smsType = CommsSmsScanPolicy.SMS_TYPE_OUTBOX,
                address = address,
                rawBody = body,
                timestampMs = t0,
                threadId = threadId,
            ),
        )
        assertEquals(null, outboxRow.scanCandidate)
        CommsSmsHarvestCommitter.commit(
            rows = listOf(outboxRow),
            watermarkToCommit = t0,
            pendingWatchToAdd = setOf(88L),
            admitInsightsOnce = { occ, ev -> if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true } },
            onInsightsInserted = { unknownContactAlerts += it.number },
            admitScanDurable = { c -> if (scanMarkers.add(c.occurrenceId)) scanRows += c; true },
            persistPendingWatch = { ids -> ids.forEach { watch.putIfAbsent(it, t0) } },
            commitWatermark = {},
        )
        assertEquals(1, insightsRows.size)
        assertEquals(1, unknownContactAlerts.size)
        assertEquals(0, scanRows.size)

        // Harvest 2: row 88 transitions OUTBOX -> SENT (moveMessageToFolder preserves _id, thread_id, DATE).
        val recon = CommsSmsHarvestCommitter.reconcileOutboundWatch(
            watchedFirstSeenMs = watch,
            queriedRowsById = mapOf(
                88L to CommsSmsHarvestCommitter.RawSmsRow(
                    rowId = 88L,
                    address = address,
                    body = body,
                    smsType = CommsSmsScanPolicy.SMS_TYPE_SENT,
                    timestampMs = t0,
                    threadId = threadId,
                ),
            ),
            nowMs = t0 + 3_000L,
        )
        val resolved = recon.resolvedSentRows.single()
        val sentCandidate = CommsSmsScanPolicy.decide(
            captureCallSmsEnabled = true,
            consentPaused = false,
            monitoringEnabled = true,
            rowId = resolved.rowId,
            smsType = resolved.smsType,
            address = resolved.address,
            rawBody = resolved.body,
            timestampMs = resolved.timestampMs,
            threadId = resolved.threadId,
        )!!
        val sentRow = CommsSmsHarvestCommitter.HarvestedSmsRow(
            dedupeKey = CommsSmsScanPolicy.occurrenceId(
                resolved.rowId,
                resolved.timestampMs,
                resolved.address,
                resolved.body,
                threadId = resolved.threadId,
            ),
            event = CommsEventEntity(
                type = "sms",
                number = resolved.address,
                direction = "outgoing",
                bodyPreview = resolved.body,
                timestamp = resolved.timestampMs,
            ),
            scanCandidate = sentCandidate,
        )
        CommsSmsHarvestCommitter.commit(
            rows = listOf(sentRow),
            watermarkToCommit = t0,
            pendingWatchToRemove = recon.idsToRemove,
            admitInsightsOnce = { occ, ev -> if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true } },
            onInsightsInserted = { unknownContactAlerts += it.number },
            admitScanDurable = { c -> if (scanMarkers.add(c.occurrenceId)) scanRows += c; true },
            commitWatermark = {},
            removePendingWatch = { ids -> ids.forEach { watch.remove(it) } },
        )
        // Harvest 3: duplicate re-read of the SENT row must stay completely idempotent.
        CommsSmsHarvestCommitter.commit(
            rows = listOf(sentRow),
            watermarkToCommit = t0,
            admitInsightsOnce = { occ, ev -> if (!insightsMarkers.add(occ)) false else { insightsRows += ev; true } },
            onInsightsInserted = { unknownContactAlerts += it.number },
            admitScanDurable = { c -> if (scanMarkers.add(c.occurrenceId)) scanRows += c; true },
            commitWatermark = {},
        )

        assertEquals("OUTBOX -> SENT must NOT duplicate Insights row", 1, insightsRows.size)
        assertEquals("OUTBOX -> SENT must NOT fire unknown-contact alert twice", 1, unknownContactAlerts.size)
        assertEquals("OUTBOX -> SENT must admit scan exactly once", 1, scanRows.size)
        assertTrue("watch set drained after SENT", watch.isEmpty())
    }
}
