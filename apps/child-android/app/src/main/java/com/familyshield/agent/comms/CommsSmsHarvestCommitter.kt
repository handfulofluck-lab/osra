package com.familyshield.agent.comms

import com.familyshield.agent.data.db.CommsEventEntity

/**
 * #1435: crash-safe, restart-idempotent commit coordinator for harvested SMS rows.
 *
 * Ordering invariant (Codex #1457 review):
 *  1. Persist each row's Insights [CommsEventEntity] once (skipped on retry if its opaque
 *     [HarvestedSmsRow.dedupeKey] is already in durable `insightsSeen`).
 *  2. Durably admit each eligible [CommsSmsScanPolicy.ScanCandidate] to `SocialScanQueue`
 *     (skipped on retry if its `occurrenceId` is already in durable `scanSeen`).
 *  3. Advance the SMS watermark **only after** every row's Insights persistence AND durable scan
 *     admission have succeeded.
 *
 * If the process stops or Room fails between Insights persistence and scan admission, the
 * watermark does not advance; the next harvest re-reads the row, skips the duplicate Insights
 * write, completes durable scan admission, and then advances the watermark.
 */
object CommsSmsHarvestCommitter {

    const val MAX_TRACKED_IDS: Int = 200

    data class HarvestedSmsRow(
        val dedupeKey: String,
        val event: CommsEventEntity,
        val scanCandidate: CommsSmsScanPolicy.ScanCandidate?,
    )

    data class Outcome(
        val insightsInserted: Int,
        val scansAdmitted: Int,
        val watermarkCommitted: Boolean,
    )

    suspend fun commit(
        rows: List<HarvestedSmsRow>,
        watermarkToCommit: Long,
        loadInsightsSeen: suspend () -> List<String>,
        saveInsightsSeen: suspend (List<String>) -> Unit,
        loadScanSeen: suspend () -> List<String>,
        saveScanSeen: suspend (List<String>) -> Unit,
        insertInsights: suspend (CommsEventEntity) -> Unit,
        onInsightsInserted: suspend (CommsEventEntity) -> Unit,
        admitScanDurable: suspend (CommsSmsScanPolicy.ScanCandidate) -> Boolean,
        commitWatermark: suspend (Long) -> Unit,
    ): Outcome {
        if (rows.isEmpty()) {
            val committed = watermarkToCommit > 0L
            if (committed) commitWatermark(watermarkToCommit)
            return Outcome(insightsInserted = 0, scansAdmitted = 0, watermarkCommitted = committed)
        }

        val insightsSeen = loadInsightsSeen().toMutableList()
        val scanSeen = loadScanSeen().toMutableList()
        var insightsInserted = 0
        var scansAdmitted = 0

        for (row in rows) {
            if (row.dedupeKey !in insightsSeen) {
                insertInsights(row.event)
                onInsightsInserted(row.event)
                insightsInserted += 1
                appendBounded(insightsSeen, row.dedupeKey)
                saveInsightsSeen(insightsSeen.toList())
            }
            val candidate = row.scanCandidate
            if (candidate != null && candidate.occurrenceId !in scanSeen) {
                val admitted = admitScanDurable(candidate)
                if (!admitted) {
                    return Outcome(
                        insightsInserted = insightsInserted,
                        scansAdmitted = scansAdmitted,
                        watermarkCommitted = false,
                    )
                }
                scansAdmitted += 1
                appendBounded(scanSeen, candidate.occurrenceId)
                saveScanSeen(scanSeen.toList())
            }
        }

        if (watermarkToCommit > 0L) {
            commitWatermark(watermarkToCommit)
        }
        return Outcome(
            insightsInserted = insightsInserted,
            scansAdmitted = scansAdmitted,
            watermarkCommitted = true,
        )
    }

    private fun appendBounded(list: MutableList<String>, key: String) {
        list.remove(key)
        list.add(key)
        while (list.size > MAX_TRACKED_IDS) {
            list.removeAt(0)
        }
    }
}
