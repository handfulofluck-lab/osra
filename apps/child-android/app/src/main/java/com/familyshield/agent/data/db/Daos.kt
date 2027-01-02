package com.familyshield.agent.data.db

import androidx.room.Dao
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
import androidx.room.Transaction

/** Data access for unsent location pings. */
@Dao
interface PendingPingDao {

    /** Inserts a batch of pending pings. */
    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insertAll(pings: List<PendingPingEntity>)

    /** How many wait, of whatever pairing. */
    @Query("SELECT COUNT(*) FROM pending_pings")
    suspend fun count(): Int

    /** Between pings read at the same moment the lower ID goes. */
    @Query("DELETE FROM pending_pings WHERE id IN (SELECT id FROM pending_pings ORDER BY readAt ASC, id ASC LIMIT :n)")
    suspend fun deleteOldest(n: Int)

    /** Stores [pings] and, in the same transaction, makes room when more than [max] wait. Returns how many had to go. */
    @Transaction
    suspend fun insertAndMakeRoom(pings: List<PendingPingEntity>, max: Int): Int {
        insertAll(pings)
        val tooMany = count() - max
        if (tooMany > 0) deleteOldest(tooMany)
        return maxOf(tooMany, 0)
    }

    /** The pings taken at [timestamp] or later, of whatever pairing. */
    @Query("SELECT * FROM pending_pings WHERE timestamp >= :timestamp")
    suspend fun takenSince(timestamp: Long): List<PendingPingEntity>

    /** The newest pings of the pairing [scope]. */
    @Query("SELECT * FROM pending_pings WHERE scanScope = :scope ORDER BY timestamp DESC, id DESC LIMIT :limit")
    suspend fun newestForScope(scope: String, limit: Int): List<PendingPingEntity>

    /** ADR-0094: deletes what was read at [readAt] or before. A row without that time is as old as can be. */
    @Query("DELETE FROM pending_pings WHERE readAt IS NULL OR readAt <= :readAt")
    suspend fun deleteReadUpTo(readAt: Long)

    /** Deletes the pings of every other pairing, and those without one. */
    @Query("DELETE FROM pending_pings WHERE scanScope IS NULL OR scanScope != :scope")
    suspend fun deleteOtherScopes(scope: String)

    /** Deletes every pending ping. */
    @Query("DELETE FROM pending_pings")
    suspend fun clear()

    /** Deletes the pings of one uploaded part (#1867); at most 500 ids, below SQLite's 999 variables. */
    @Query("DELETE FROM pending_pings WHERE id IN (:ids)")
    suspend fun deleteByIds(ids: List<Long>)
}

/** Data access for raw foreground usage events. */
@Dao
interface UsageEventDao {

    /** Records one foreground-app event. */
    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insert(event: UsageEventEntity)

    /** Returns the oldest stored event timestamp, or null when empty. */
    @Query("SELECT MIN(timestamp) FROM usage_events")
    suspend fun oldestTimestamp(): Long?

    /** Returns all events at or after [timestamp], oldest first. */
    @Query("SELECT * FROM usage_events WHERE timestamp >= :timestamp ORDER BY timestamp ASC")
    suspend fun since(timestamp: Long): List<UsageEventEntity>

    /** Deletes the events of every other pairing, and those without one. */
    @Query("DELETE FROM usage_events WHERE scanScope IS NULL OR scanScope != :scope")
    suspend fun deleteOtherScopes(scope: String)

    /** The newest event collected in a settings period that is known and is not [period]. */
    @Query("SELECT MAX(timestamp) FROM usage_events WHERE consentPeriod IS NOT NULL AND consentPeriod != :period")
    suspend fun newestOfOtherPeriod(period: String): Long?

    /** ADR-0094: deletes what was read at [readAt] or before. A row without that time is as old as can be. */
    @Query("DELETE FROM usage_events WHERE readAt IS NULL OR readAt <= :readAt")
    suspend fun deleteReadUpTo(readAt: Long)

    /** Deletes the marks [names] up to [timestamp], see [com.familyshield.agent.telemetry.WaitingUsage]. */
    @Query("DELETE FROM usage_events WHERE packageId IN (:names) AND timestamp <= :timestamp")
    suspend fun deleteMarks(names: List<String>, timestamp: Long)

    /** Deletes every event. */
    @Query("DELETE FROM usage_events")
    suspend fun clear()

    /** Deletes events older than [timestamp] (already aggregated). */
    @Query("DELETE FROM usage_events WHERE timestamp < :timestamp")
    suspend fun deleteOlderThan(timestamp: Long)
}

/** Data access for the key/value agent state (e.g. telemetry watermark). */
@Dao
interface AgentStateDao {

    /** Returns the stored long for [key], or null. */
    @Query("SELECT valueLong FROM agent_state WHERE `key` = :key")
    suspend fun get(key: String): Long?

    /** Upserts [value] for [key]. */
    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun set(entity: AgentStateEntity)
}

/** Data access for unsent call/SMS events (Feature #6). */
@Dao
interface CommsEventDao {

    /** Inserts one comms event. */
    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insert(event: CommsEventEntity)

    /** Returns all events, oldest first. */
    @Query("SELECT * FROM comms_events ORDER BY timestamp ASC")
    suspend fun all(): List<CommsEventEntity>

    /** ADR-0094: deletes what was read at [readAt] or before. A row without that time is as old as can be. */
    @Query("DELETE FROM comms_events WHERE readAt IS NULL OR readAt <= :readAt")
    suspend fun deleteReadUpTo(readAt: Long)

    /** Deletes the events of every other pairing, and those without one. */
    @Query("DELETE FROM comms_events WHERE scanScope IS NULL OR scanScope != :scope")
    suspend fun deleteOtherScopes(scope: String)

    @Query("DELETE FROM comms_events WHERE id IN (:ids)")
    suspend fun delete(ids: List<Long>)

    /** Deletes every event. */
    @Query("DELETE FROM comms_events")
    suspend fun clear()

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertOccurrenceMarker(marker: SmsHarvestOccurrenceEntity): Long

    /**
     * #1435 (Codex #1457 7365713703): prunes only markers whose row timestamp is at or below
     * [maxPrunableTs] (the committed checkpoint watermark), so rows not yet excluded from future
     * harvests can never lose their idempotency markers.
     */
    @Query(
        "DELETE FROM sms_harvest_occurrences WHERE stage = :stage AND committedAtMs <= :maxPrunableTs AND rowid NOT IN " +
            "(SELECT rowid FROM sms_harvest_occurrences WHERE stage = :stage ORDER BY committedAtMs DESC, rowid DESC LIMIT :keep)",
    )
    suspend fun pruneOccurrenceMarkers(stage: String, keep: Int, maxPrunableTs: Long)

    @Query("SELECT * FROM sms_harvest_occurrences WHERE stage = 'pending_outbound' ORDER BY committedAtMs ASC")
    suspend fun pendingOutboundWatch(): List<SmsHarvestOccurrenceEntity>

    @Query("DELETE FROM sms_harvest_occurrences WHERE stage = 'pending_outbound' AND occurrenceId IN (:rowIds)")
    suspend fun removePendingOutboundWatch(rowIds: List<String>)

    @Query("DELETE FROM sms_harvest_occurrences WHERE stage = 'pending_outbound'")
    suspend fun clearPendingOutboundWatch()

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertAgentState(entity: AgentStateEntity)

    /**
     * #1435 (osra-security#117): atomically clears the pending-outbound SMS watch set, resets
     * every comms watermark/floor, and advances `comms_consent_epoch` last — all inside one
     * SQLite transaction so a crash or DB error can never leave old watch entries behind an
     * already-acknowledged consent epoch.
     */
    @Transaction
    suspend fun resetCommsConsentAtomically(
        resetEntries: List<AgentStateEntity>,
        consentEpochEntry: AgentStateEntity,
    ) {
        com.familyshield.agent.comms.CommsSmsHarvestCommitter.applyConsentReset(
            clearPendingWatch = { clearPendingOutboundWatch() },
            resetWatermarksAndFloors = {
                for (entry in resetEntries) {
                    upsertAgentState(entry)
                }
            },
            commitConsentEpoch = { upsertAgentState(consentEpochEntry) },
        )
    }

    /**
     * #1435: atomically records the durable occurrence key and inserts the SMS Insights row in a
     * single SQLite transaction. Returns `true` when inserted now, `false` when already admitted.
     * Pruning runs only after the harvest watermark has durably committed (Codex #1457).
     */
    @Transaction
    suspend fun insertSmsOnce(
        occurrenceId: String,
        event: CommsEventEntity,
        committedAtMs: Long,
    ): Boolean {
        val inserted = insertOccurrenceMarker(
            SmsHarvestOccurrenceEntity(
                stage = "insights",
                occurrenceId = occurrenceId,
                committedAtMs = committedAtMs,
            ),
        )
        if (inserted == -1L) return false
        insert(event)
        return true
    }
}

/** Plan 2.6: the durable scan queue. */
@Dao
interface PendingScanDao {
    @Insert
    suspend fun insert(scan: PendingScanEntity): Long

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertOccurrenceMarker(marker: SmsHarvestOccurrenceEntity): Long

    @Query(
        "DELETE FROM sms_harvest_occurrences WHERE stage = :stage AND committedAtMs <= :maxPrunableTs AND rowid NOT IN " +
            "(SELECT rowid FROM sms_harvest_occurrences WHERE stage = :stage ORDER BY committedAtMs DESC, rowid DESC LIMIT :keep)",
    )
    suspend fun pruneOccurrenceMarkers(stage: String, keep: Int, maxPrunableTs: Long)

    /** The scan marks from [from] up to, not including, [until], through the primary key. */
    @Query(
        "SELECT occurrenceId FROM sms_harvest_occurrences " +
            "WHERE stage = 'scan' AND occurrenceId >= :from AND occurrenceId < :until",
    )
    suspend fun scanMarksBetween(from: String, until: String): List<String>

    /**
     * #1435: atomically records the durable occurrence key and inserts the pending scan row in a
     * single SQLite transaction. Returns the new pending-scan row ID, or null when already admitted
     * (idempotent across crashes/restarts even if the row was already flushed and deleted).
     * Pruning runs only after the harvest watermark has durably committed (Codex #1457).
     */
    @Transaction
    suspend fun insertOnce(
        occurrenceId: String,
        scan: PendingScanEntity,
        committedAtMs: Long,
    ): Long? {
        val inserted = insertOccurrenceMarker(
            SmsHarvestOccurrenceEntity(
                stage = "scan",
                occurrenceId = occurrenceId,
                committedAtMs = committedAtMs,
            ),
        )
        if (inserted == -1L) return null
        return insert(scan)
    }

    /** Oldest rows first, so a backlog drains in order. */
    @Query("SELECT * FROM pending_scans ORDER BY createdAt ASC, id ASC LIMIT :limit")
    suspend fun oldest(limit: Int): List<PendingScanEntity>

    /** Oldest rows strictly belonging to [scope]. */
    @Query("SELECT * FROM pending_scans WHERE scanScope = :scope AND previewToken IS NULL ORDER BY createdAt ASC, id ASC LIMIT :limit")
    suspend fun oldestForScope(scope: String, limit: Int): List<PendingScanEntity>

    /** Newest rows of [scope] from [notAfter] or before, the newest one first. */
    @Query("SELECT * FROM pending_scans WHERE scanScope = :scope AND previewToken IS NULL AND createdAt <= :notAfter ORDER BY createdAt DESC, id DESC LIMIT :limit")
    suspend fun newestForScope(scope: String, notAfter: Long, limit: Int): List<PendingScanEntity>

    @Query("DELETE FROM pending_scans WHERE id = :id")
    suspend fun delete(id: Long)

    @Query("UPDATE pending_scans SET attempts = attempts + 1 WHERE id = :id")
    suspend fun bumpAttempts(id: Long)

    @Query("UPDATE pending_scans SET eventId = :eventId WHERE id = :id")
    suspend fun setEventId(id: Long, eventId: String)

    @Query("SELECT COUNT(*) FROM pending_scans")
    suspend fun count(): Int

    @Query("SELECT COUNT(*) FROM pending_scans WHERE scanScope = :scope")
    suspend fun countForScope(scope: String): Int

    @Query("DELETE FROM pending_scans WHERE scanScope IS NULL OR scanScope != :scope")
    suspend fun deleteOtherScopes(scope: String): Int

    @Query("DELETE FROM pending_scans WHERE app = :app AND previewToken IS NULL")
    suspend fun deleteForApp(app: String): Int

    @Query("DELETE FROM pending_scans")
    suspend fun deleteAll(): Int

    /** Deletes the oldest row of the chat with the most rows; between equals the one read first, then the lower id. */
    @Query(
        "DELETE FROM pending_scans WHERE id = (SELECT p.id FROM pending_scans p JOIN " +
            "(SELECT app, contact, secondCopy, COUNT(*) AS n FROM pending_scans GROUP BY app, contact, secondCopy) f " +
            "ON p.app = f.app AND p.contact IS f.contact AND p.secondCopy = f.secondCopy " +
            "ORDER BY f.n DESC, p.createdAt ASC, p.id ASC LIMIT 1)",
    )
    suspend fun deleteOldestOfFullestChat(): Int

    /**
     * Stores [scan] and, in the same transaction, makes room when more than [max] rows wait. With an [occurrenceId] it is
     * stored once, see [insertOnce]. The answer is the new row's ID, or null when it was stored before, and how many
     * rows had to go.
     */
    @Transaction
    suspend fun insertAndMakeRoom(scan: PendingScanEntity, occurrenceId: String?, committedAtMs: Long, max: Int): Pair<Long?, Int> {
        val id = (if (occurrenceId == null) insert(scan) else insertOnce(occurrenceId, scan, committedAtMs)) ?: return null to 0
        var dropped = 0
        while (count() > max && deleteOldestOfFullestChat() > 0) dropped++
        return id to dropped
    }

    /** Deletes the rows of [app] that were read up to and including [upTo]. */
    @Query("DELETE FROM pending_scans WHERE app = :app AND previewToken IS NULL AND createdAt <= :upTo")
    suspend fun deleteForAppUpTo(app: String, upTo: Long): Int

    /** The latest [PendingScanEntity.createdAt] of [app], or null when nothing of it waits. */
    @Query("SELECT MAX(createdAt) FROM pending_scans WHERE app = :app")
    suspend fun newestOf(app: String): Long?

    @Query("SELECT DISTINCT app FROM pending_scans")
    suspend fun apps(): List<String>

    @Query("DELETE FROM pending_scans WHERE createdAt <= :olderThanMs OR attempts >= :maxAttempts")
    suspend fun purge(olderThanMs: Long, maxAttempts: Int): Int
}

/** Data access for waiting searches (ADR-0094). */
@Dao
interface PendingSearchDao {

    @Insert
    suspend fun insert(search: PendingSearchEntity): Long

    @Query("SELECT COUNT(*) FROM pending_searches")
    suspend fun count(): Int

    /** Between searches read at the same moment the lower ID goes. */
    @Query("DELETE FROM pending_searches WHERE id IN (SELECT id FROM pending_searches ORDER BY readAt ASC, id ASC LIMIT :n)")
    suspend fun deleteOldest(n: Int)

    /** Stores [search] and, in the same transaction, makes room when more than [max] wait. Returns how many had to go. */
    @Transaction
    suspend fun insertAndMakeRoom(search: PendingSearchEntity, max: Int): Int {
        insert(search)
        val tooMany = count() - max
        if (tooMany > 0) deleteOldest(tooMany)
        return maxOf(tooMany, 0)
    }

    @Query("SELECT * FROM pending_searches ORDER BY id DESC LIMIT 1")
    suspend fun newest(): PendingSearchEntity?

    @Query("SELECT * FROM pending_searches WHERE id > :id ORDER BY id ASC LIMIT 1")
    suspend fun nextAfter(id: Long): PendingSearchEntity?

    @Query("SELECT DISTINCT engine FROM pending_searches")
    suspend fun engines(): List<String>

    @Query("DELETE FROM pending_searches WHERE id = :id")
    suspend fun delete(id: Long)

    /** Deletes what [engines] have up to [upTo], see [com.familyshield.agent.social.SwitchOffMarks]. */
    @Query("DELETE FROM pending_searches WHERE engine IN (:engines) AND readAt <= :upTo")
    suspend fun deleteForEnginesUpTo(engines: List<String>, upTo: Long)

    @Query("SELECT MAX(readAt) FROM pending_searches WHERE engine = :engine")
    suspend fun newestOf(engine: String): Long?

    /** Deletes what was read at [readAt] or before. */
    @Query("DELETE FROM pending_searches WHERE readAt <= :readAt")
    suspend fun deleteReadUpTo(readAt: Long)

    /** Deletes the searches of every other pairing. */
    @Query("DELETE FROM pending_searches WHERE scanScope != :scope")
    suspend fun deleteOtherScopes(scope: String)

    @Query("DELETE FROM pending_searches")
    suspend fun clear()
}
