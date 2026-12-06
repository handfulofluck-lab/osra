package com.familyshield.agent.comms

import com.familyshield.agent.data.db.CommsEventEntity

/**
 * #1435: crash-safe, atomically idempotent commit coordinator for harvested SMS rows.
 *
 * Ordering invariant (Codex #1457 reviews 7360235099, 7361668361, 7364846358, 7365713703;
 * Ahmed osra-security#113 7365576993):
 *  1. Persist any newly observed incomplete outbound row IDs (`OUTBOX`/`QUEUED`/`FAILED`) into the
 *     bounded durable watch set BEFORE advancing the watermark, so no retry or delayed send can be
 *     missed if the process crashes after watermark commit.
 *  2. Atomically admit each completed row's Insights [CommsEventEntity] keyed by opaque
 *     [HarvestedSmsRow.dedupeKey] (inside a single Room `@Transaction` via
 *     `CommsEventDao.insertSmsOnce`). [onInsightsInserted] fires only when newly inserted.
 *  3. Atomically admit each eligible [CommsSmsScanPolicy.ScanCandidate] to `SocialScanQueue`
 *     keyed by `candidate.occurrenceId` (inside a single Room `@Transaction` via
 *     `PendingScanDao.insertOnce`).
 *  4. Advance the SMS watermark **only after** every row's Insights admission AND durable scan
 *     admission have succeeded.
 *  5. Remove resolved, deleted, or expired row IDs from the pending-outbound watch set **only
 *     after** admission and watermark commit succeed, and **before** pruning occurrence markers.
 *  6. Prune committed occurrence markers strictly for rows excluded by the committed checkpoint
 *     watermark (`committedAtMs <= maxPrunableTs`), so neither a held watermark nor clock skew can
 *     ever evict markers for rows a later harvest may still re-read.
 */
object CommsSmsHarvestCommitter {

    const val DEFAULT_MARKER_RETENTION: Int = 500

    data class HarvestedSmsRow(
        val dedupeKey: String,
        val event: CommsEventEntity,
        val scanCandidate: CommsSmsScanPolicy.ScanCandidate?,
    )

    data class RawSmsRow(
        val rowId: Long,
        val address: String,
        val body: String,
        val smsType: Int,
        val timestampMs: Long,
        val threadId: Long = -1L,
    )

    data class WatchReconciliation(
        val resolvedSentRows: List<RawSmsRow>,
        val idsToRemove: Set<Long>,
    )

    data class Outcome(
        val insightsInserted: Int,
        val scansAdmitted: Int,
        val watermarkCommitted: Boolean,
    )

    /**
     * #1435 (Ahmed & Codex osra-security#113): reconciles the durable watch set of incomplete
     * outbound SMS row IDs (`OUTBOX`, `QUEUED`, `FAILED`) against the live `Telephony.Sms` rows
     * queried by `_ID`.
     * - When [queriedRowsById] is `null` (provider query returned a null cursor / unavailable),
     *   reconciliation is skipped completely and EVERY watched id is retained for the next harvest.
     * - A row now in `SENT` is returned in [WatchReconciliation.resolvedSentRows] and scheduled
     *   for removal once durably admitted.
     * - A row still in `OUTBOX`/`QUEUED`/`FAILED` stays watched until it sends, disappears, or
     *   exceeds [ttlMs] from its first-seen timestamp.
     * - A row absent from a successful non-null query (deleted) or replaced by a non-outbound type
     *   (e.g., `INBOX` reusing a deleted `_id`, which the `DATE > from` query handles independently)
     *   is removed from the watch set.
     */
    fun reconcileOutboundWatch(
        watchedFirstSeenMs: Map<Long, Long>,
        queriedRowsById: Map<Long, RawSmsRow>?,
        nowMs: Long,
        ttlMs: Long = CommsSmsScanPolicy.PENDING_OUTBOUND_TTL_MS,
    ): WatchReconciliation {
        if (watchedFirstSeenMs.isEmpty() || queriedRowsById == null) {
            return WatchReconciliation(emptyList(), emptySet())
        }
        val resolved = mutableListOf<RawSmsRow>()
        val toRemove = LinkedHashSet<Long>()
        for ((rowId, firstSeenMs) in watchedFirstSeenMs) {
            val row = queriedRowsById[rowId]
            when {
                row == null -> toRemove.add(rowId)
                row.smsType == CommsSmsScanPolicy.SMS_TYPE_SENT -> {
                    resolved.add(row)
                    toRemove.add(rowId)
                }
                CommsSmsScanPolicy.isWatchableOutboundType(row.smsType) -> {
                    if (nowMs - firstSeenMs > ttlMs) {
                        toRemove.add(rowId)
                    }
                }
                else -> toRemove.add(rowId)
            }
        }
        return WatchReconciliation(resolvedSentRows = resolved, idsToRemove = toRemove)
    }

    suspend fun commit(
        rows: List<HarvestedSmsRow>,
        watermarkToCommit: Long,
        pendingWatchToAdd: Set<Long> = emptySet(),
        pendingWatchToRemove: Set<Long> = emptySet(),
        admitInsightsOnce: suspend (occurrenceId: String, event: CommsEventEntity) -> Boolean,
        onInsightsInserted: suspend (CommsEventEntity) -> Unit,
        admitScanDurable: suspend (CommsSmsScanPolicy.ScanCandidate) -> Boolean,
        persistPendingWatch: suspend (Set<Long>) -> Unit = {},
        commitWatermark: suspend (Long) -> Unit,
        removePendingWatch: suspend (Set<Long>) -> Unit = {},
        pruneCommittedMarkers: suspend (maxPrunableTs: Long) -> Unit = {},
    ): Outcome {
        if (pendingWatchToAdd.isNotEmpty()) {
            persistPendingWatch(pendingWatchToAdd)
        }
        if (rows.isEmpty()) {
            val committed = watermarkToCommit > 0L
            if (committed) {
                commitWatermark(watermarkToCommit)
            }
            if (pendingWatchToRemove.isNotEmpty()) {
                removePendingWatch(pendingWatchToRemove)
            }
            if (committed) {
                pruneCommittedMarkers(watermarkToCommit)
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
        if (pendingWatchToRemove.isNotEmpty()) {
            removePendingWatch(pendingWatchToRemove)
        }
        if (watermarkToCommit > 0L) {
            pruneCommittedMarkers(watermarkToCommit)
        }
        return Outcome(
            insightsInserted = insightsInserted,
            scansAdmitted = scansAdmitted,
            watermarkCommitted = true,
        )
    }

    /**
     * #1435 (osra-security#117): crash-safe consent-reset sequence invoked inside Room's single
     * `@Transaction` (`CommsEventDao.resetCommsConsentAtomically`). Clears the pending-outbound SMS
     * watch and resets all floors/watermarks BEFORE advancing the consent epoch, so any storage
     * failure leaves the epoch unadvanced and a clean retry completes the reset.
     */
    suspend fun applyConsentReset(
        clearPendingWatch: suspend () -> Unit,
        resetWatermarksAndFloors: suspend () -> Unit,
        commitConsentEpoch: suspend () -> Unit,
    ) {
        clearPendingWatch()
        resetWatermarksAndFloors()
        commitConsentEpoch()
    }
}
