package com.familyshield.agent.telemetry

import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.WaitingGate
import com.familyshield.agent.data.db.AgentStateEntity
import com.familyshield.agent.data.db.FamilyShieldDatabase
import com.familyshield.agent.data.db.UsageEventEntity
import com.familyshield.agent.data.ownedBy
import java.time.Instant
import java.time.LocalDate

/**
 * ADR-0094 for app use: what waits is deleted seven days after it was read, stays through a pause, and no window reaches
 * into one. Used by [UsageReporter], which holds its lock around every call except [mark].
 */
internal class WaitingUsage(
    private val db: FamilyShieldDatabase,
    private val settings: AgentSettings,
    private val gate: WaitingGate,
) {
    private val events get() = db.usageEventDao()
    private val state get() = db.agentStateDao()

    /** Notes a pause or its end between the events, so that the time in between is counted for no app. */
    suspend fun mark(paused: Boolean, atMs: Long) {
        val owner = settings.ownerForNewRowSync() ?: return
        // The period is unknown at both moments, and a mark must not say that something of an earlier one waits.
        events.insert(
            UsageEventEntity(packageId = if (paused) PAUSED else RESUMED, timestamp = atMs)
                .ownedBy(owner.copy(consentPeriod = null), gate.now()),
        )
    }

    /** The mark of the last resume may be missing, when the app died before it was stored. */
    suspend fun markResumeIfMissing(resumedAtMs: Long) {
        if (events.since(resumedAtMs).none { it.packageId == RESUMED }) mark(paused = false, resumedAtMs)
    }

    /** Usage up to [endMs] is from before a pause, and the next one starts at [resumedAtMs]. */
    data class BeforePause(val startMs: Long, val endMs: Long, val resumedAtMs: Long, val hasUsage: Boolean)

    /** The oldest pause in what waits, or null when there is none. */
    suspend fun firstPause(): BeforePause? {
        val startMs = state.get(UsageReporter.KEY_WATERMARK) ?: events.oldestTimestamp() ?: return null
        val waiting = events.since(startMs)
        val resumed = waiting.firstOrNull { it.packageId == RESUMED } ?: return null
        val before = waiting.filter { it.timestamp <= resumed.timestamp }
        // The mark of the pause, or without one the last event: nothing after that is certain.
        val endMs = before.lastOrNull { it.packageId != RESUMED }?.timestamp ?: startMs
        val hasUsage = settings.pendingUsageBatchJson() != null ||
            before.any { it.timestamp < endMs && it.packageId != PAUSED && it.packageId != RESUMED }
        return BeforePause(startMs, endMs, resumed.timestamp, hasUsage)
    }

    /** What was before [pause] is delivered: counting goes on at its end. */
    suspend fun goOnAfter(pause: BeforePause) {
        state.set(AgentStateEntity(UsageReporter.KEY_WATERMARK, pause.resumedAtMs))
        events.deleteOlderThan(pause.resumedAtMs)
        events.deleteMarks(listOf(PAUSED, RESUMED), pause.resumedAtMs)
    }

    /** The events to count in `[fromMs, endMs)`. A mark ends the interval before it, like our own window does. */
    suspend fun read(fromMs: Long, endMs: Long, ownPackage: String): List<UsageEventEntity> =
        events.since(fromMs)
            .filter { it.timestamp < endMs && gate.isYoung(it.readAt) }
            .map { if (it.packageId == PAUSED || it.packageId == RESUMED) it.copy(packageId = ownPackage) else it }

    /** Deletes what was read seven days ago or before; also during a pause and offline. */
    suspend fun deleteTooOld() {
        if (gate.ended()) {
            events.clear()
            settings.forgetWaitingUsage()
            return
        }
        val json = settings.pendingUsageBatchJson()
        if (json != null) {
            val sealed = SealedUsageBatchCodec.decode(json)
            val left = sealed?.keepWindows { isYoung(it.windowId, sealed) }
            when {
                left == null -> settings.setPendingUsageBatchJson(null)
                left.windows.isEmpty() -> {
                    // Its events may be a little younger. They go too: the server may have counted them already.
                    events.deleteOlderThan(left.batchEndMs)
                    state.set(AgentStateEntity(UsageReporter.KEY_WATERMARK, left.batchEndMs))
                    settings.forgetWaitingUsage()
                }
                left !== sealed -> settings.setPendingUsageBatchJson(SealedUsageBatchCodec.encode(left))
            }
        }
        // Minutes that wait for a window of their day: tomorrow there is none, and a pause may be longer than that.
        val deferredDay = settings.deferredBackfillDay()
        if (deferredDay != null && deferredDay != LocalDate.now().toString()) settings.setDeferredBackfill(null, emptyMap())
        events.deleteReadUpTo(gate.tooOldAt())
        if (settings.usageRemainderMs().isNotEmpty() && !gate.isYoung(state.get(KEY_REMAINDER_READ_AT))) {
            settings.setUsageRemainderMs(emptyMap(), null)
        }
    }

    /** Asked right before each request. */
    fun mayGo(batch: SealedUsageBatch): Boolean = gate.maySend() && batch.windows.all { isYoung(it.windowId, batch) }

    private fun isYoung(windowId: String, batch: SealedUsageBatch) = gate.isYoung(batch.readAt[windowId])

    /**
     * Notes for each window, and for the parts of a minute that are left over, when the oldest event in it was read.
     * [carried] says whether parts of a minute from the window before were counted in.
     */
    suspend fun withReadTimes(batch: SealedUsageBatch, events: List<UsageEventEntity>, carried: Boolean): SealedUsageBatch {
        val now = gate.now()
        val ofCarry = state.get(KEY_REMAINDER_READ_AT)?.takeIf { carried }
        fun oldestIn(startMs: Long, endMs: Long): Long {
            val before = events.lastOrNull { it.timestamp <= startMs && it.timestamp + MAX_GAP_MS > startMs }
            val inside = events.filter { it.timestamp in (startMs + 1) until endMs }
            return (inside + listOfNotNull(before)).mapNotNull { it.readAt }.minOrNull() ?: now
        }
        val times = batch.windows.mapIndexed { i, w ->
            val oldest = oldestIn(Instant.parse(w.startedAt).toEpochMilli(), Instant.parse(w.endedAt).toEpochMilli())
            w.windowId to if (i == 0 && ofCarry != null) minOf(oldest, ofCarry) else oldest
        }.toMap()
        val lastDay = batch.windows.lastOrNull { it.childLocalDate == batch.finalRemainderDay }?.let { times[it.windowId] }
        val ofRest = lastDay ?: listOfNotNull(events.firstOrNull()?.readAt, ofCarry).minOrNull() ?: now
        return batch.copy(readAt = times, remainderReadAt = ofRest)
    }

    /** The one number for a request with [events]; without any it is the present one. */
    fun planVersionOf(events: List<UsageEventEntity>, present: Int?): Int? {
        val numbers = events.map { it.planVersion }
        return if (numbers.isEmpty()) present else if (null in numbers) null else numbers.minOf { it!! }
    }

    suspend fun rememberRemainder(batch: SealedUsageBatch) {
        batch.remainderReadAt?.let { state.set(AgentStateEntity(KEY_REMAINDER_READ_AT, it)) }
    }

    companion object {
        /** Never sent: [read] turns them into our own package, which counts for nobody. */
        const val PAUSED = "osra.paused"
        const val RESUMED = "osra.resumed"
        private const val KEY_REMAINDER_READ_AT = "telemetry_remainder_read_at"
    }
}
