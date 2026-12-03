package com.familyshield.agent.comms

import com.familyshield.agent.data.db.CommsEventEntity

/**
 * #1435: crash-safe, atomically idempotent commit coordinator for harvested SMS rows.
 *
 * Ordering invariant (Codex #1457 reviews 7360235099 & 7361668361):
 *  1. Atomically admit each row's Insights [CommsEventEntity] keyed by opaque
 *     [HarvestedSmsRow.dedupeKey] (inside a single Room `@Transaction` via
 *     `CommsEventDao.insertSmsOnce`, so a crash at any point cannot duplicate the row on retry).
 *     [onInsightsInserted] fires only when the row is newly inserted.
 *  2. Atomically admit each eligible [CommsSmsScanPolicy.ScanCandidate] to `SocialScanQueue`
 *     keyed by `candidate.occurrenceId` (inside a single Room `@Transaction` via
 *     `PendingScanDao.insertOnce`, so a crash after insert and before watermark commit cannot
 *     duplicate the queued scan on retry with fresh in-memory state).
 *  3. Advance the SMS watermark **only after** every row's Insights admission AND durable scan
 *     admission have succeeded.
 */
object CommsSmsHarvestCommitter {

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
        admitInsightsOnce: suspend (occurrenceId: String, event: CommsEventEntity) -> Boolean,
        onInsightsInserted: suspend (CommsEventEntity) -> Unit,
        admitScanDurable: suspend (CommsSmsScanPolicy.ScanCandidate) -> Boolean,
        commitWatermark: suspend (Long) -> Unit,
    ): Outcome {
        if (rows.isEmpty()) {
            val committed = watermarkToCommit > 0L
            if (committed) commitWatermark(watermarkToCommit)
            return Outcome(insightsInserted = 0, scansAdmitted = 0, watermarkCommitted = committed)
        }

        var insightsInserted = 0
        var scansAdmitted = 0

        for (row in rows) {
            val newlyInserted = admitInsightsOnce(row.dedupeKey, row.event)
            if (newlyInserted) {
                onInsightsInserted(row.event)
                insightsInserted += 1
            }
            val candidate = row.scanCandidate
            if (candidate != null) {
                val admitted = admitScanDurable(candidate)
                if (!admitted) {
                    return Outcome(
                        insightsInserted = insightsInserted,
                        scansAdmitted = scansAdmitted,
                        watermarkCommitted = false,
                    )
                }
                scansAdmitted += 1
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
}
