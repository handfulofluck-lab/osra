package com.familyshield.agent.comms

import com.familyshield.agent.data.db.CommsEventEntity

/**
 * #1435: crash-safe, atomically idempotent commit coordinator for harvested SMS rows.
 *
 * Ordering invariant (Codex #1457 reviews 7360235099, 7361668361, 7364846358):
 *  1. Atomically admit each row's Insights [CommsEventEntity] keyed by opaque
 *     [HarvestedSmsRow.dedupeKey] (inside a single Room `@Transaction` via
 *     `CommsEventDao.insertSmsOnce`, so a crash at any point cannot duplicate the row on retry).
 *     [onInsightsInserted] fires only when the row is newly inserted.
 *  2. Atomically admit each eligible [CommsSmsScanPolicy.ScanCandidate] to `SocialScanQueue`
 *     keyed by `candidate.occurrenceId` (inside a single Room `@Transaction` via
 *     `PendingScanDao.insertOnce`).
 *  3. Advance the SMS watermark **only after** every row's Insights admission AND durable scan
 *     admission have succeeded.
 *  4. Prune committed occurrence markers **only after** the watermark has durably advanced, so a
 *     harvest exceeding the marker retention count (e.g. 501+ rows) that crashes before watermark
 *     commit retains every uncommitted marker and never re-admits rows on retry.
 */
object CommsSmsHarvestCommitter {

    const val DEFAULT_MARKER_RETENTION: Int = 500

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
        pruneCommittedMarkers: suspend () -> Unit = {},
    ): Outcome {
        if (rows.isEmpty()) {
            val committed = watermarkToCommit > 0L
            if (committed) {
                commitWatermark(watermarkToCommit)
                pruneCommittedMarkers()
            }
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
        pruneCommittedMarkers()
        return Outcome(
            insightsInserted = insightsInserted,
            scansAdmitted = scansAdmitted,
            watermarkCommitted = true,
        )
    }

    /**
     * #1435 (Codex osra-security#113): bounds the SMS watermark strictly before the earliest
     * recent in-flight `OUTBOX`/`QUEUED` row so its subsequent transition to `SENT` is never
     * skipped, while preventing an old stuck outbox row (> [CommsSmsScanPolicy.PENDING_OUTBOX_HOLD_MS])
     * from holding back newer messages indefinitely.
     */
    fun effectiveWatermark(
        newestCompletedTs: Long,
        earliestPendingOutboundTs: Long?,
        previousWatermark: Long,
        nowMs: Long,
    ): Long {
        val candidate = CommsWatermarkPolicy.nextWatermark(newestCompletedTs, nowMs)
        if (earliestPendingOutboundTs == null) return candidate
        if (nowMs - earliestPendingOutboundTs > CommsSmsScanPolicy.PENDING_OUTBOX_HOLD_MS) return candidate
        val held = (earliestPendingOutboundTs - 1L).coerceAtLeast(previousWatermark)
        return if (candidate <= 0L) 0L else minOf(candidate, held)
    }
}
