package com.familyshield.agent.services

import android.util.Log
import com.familyshield.agent.data.RowOwner
import com.familyshield.agent.data.WaitingData
import com.familyshield.agent.data.WaitingGate
import com.familyshield.agent.data.db.PendingPingDao
import com.familyshield.agent.data.db.PendingPingEntity
import com.familyshield.agent.data.ownedBy
import com.familyshield.agent.network.InParts
import com.familyshield.agent.network.dto.LocationPingBatchDto
import com.familyshield.agent.network.dto.LocationPingDto
import com.familyshield.agent.setup.PairingClassifier
import com.familyshield.agent.setup.ScanScopeDecision
import java.time.Instant
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import retrofit2.HttpException

/** A ping in memory with the pairing and settings period it was taken in. */
internal data class OwnedPing(val ping: LocationPingDto, val owner: RowOwner, val readAt: Long)

/**
 * Stores and sends the waiting location pings, for [PositionUploads]. A ping goes only to the pairing it
 * was taken in: pings of an earlier pairing are deleted, never sent. While the pairing cannot be read they wait, and also
 * during a pause (ADR-0094).
 */
internal class WaitingPings(
    private val dao: PendingPingDao,
    private val pairing: suspend () -> ScanScopeDecision,
    /** Child and device ID of the present pairing. */
    private val ids: suspend () -> Pair<String?, String?>,
    private val post: suspend (LocationPingBatchDto, planVersion: Int?) -> Unit,
    private val gate: WaitingGate,
    private val nowWallMs: () -> Long = System::currentTimeMillis,
    private val log: (String) -> Unit = {},
) {
    /** [KEPT]: some still wait, although others may have been sent. [PAUSED]: a try is of no use before protection is back. */
    enum class Outcome { SENT, NOTHING, KEPT, PAUSED }

    /**
     * [fresh] pings go into the table first, so a stop at any point loses none; [onStored] says that they are there, or
     * that nobody may keep them. Then everything goes out newest first, so the parent's map is right after the first
     * request (#1867).
     *
     * @param mayGoOn asked before every request; false when the pairing is another one by now.
     * @param onSent the pings of one request, once the server has them.
     */
    suspend fun send(
        fresh: List<OwnedPing>,
        onStored: () -> Unit = {},
        mayGoOn: () -> Boolean = { true },
        onSent: (List<LocationPingDto>) -> Unit = {},
    ): Outcome {
        val decision = pairing()
        if (decision == ScanScopeDecision.Unpaired || gate.ended()) {
            dao.clear()
            onStored()
            return Outcome.NOTHING
        }
        // Whole or not at all: a ping must not be both in the table and still in memory because the time ran out here.
        withContext(NonCancellable) {
            store(fresh)
            onStored()
        }
        dao.deleteReadUpTo(gate.tooOldAt())
        if (gate.paused()) return Outcome.PAUSED
        val scope = (decision as? ScanScopeDecision.Value)?.scope ?: return Outcome.KEPT
        val (childId, deviceId) = ids()
        if (childId == null || deviceId == null || PairingClassifier.enrollmentScope(childId, deviceId) != scope) {
            return Outcome.KEPT
        }
        dao.deleteOtherScopes(scope)
        var outcome = Outcome.NOTHING
        val parts = InParts<PendingPingEntity>(
            max = MAX_PER_REQUEST,
            post = { rows ->
                logged(rows) { post(LocationPingBatchDto(rows.map { it.toDto() }, childId, deviceId), rows.first().planVersion) }
                onSent(rows.map { it.toDto() })
            },
            // What has arrived must not be sent again because the time ran out here.
            settle = { rows -> withContext(NonCancellable) { dao.deleteByIds(rows.map { it.id }) } },
            mayContinue = { gate.maySend() && mayGoOn() },
            mayGo = { gate.isYoung(it.readAt) },
            together = { it.planVersion },
        )
        try {
            while (true) {
                // Again for every round: what has become too old meanwhile must not come up again.
                dao.deleteReadUpTo(gate.tooOldAt())
                val rows = dao.newestForScope(scope, MAX_PER_REQUEST)
                if (rows.isEmpty()) return outcome
                if (!parts.send(rows)) return if (gate.maySend()) Outcome.KEPT else Outcome.PAUSED
                outcome = Outcome.SENT
            }
        } catch (e: CancellationException) {
            throw e // NOTE: never swallow coroutine cancellation
        } catch (e: Exception) {
            return Outcome.KEPT
        }
    }

    private suspend fun logged(rows: List<PendingPingEntity>, post: suspend () -> Unit) {
        try {
            post()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            log(logLine(rows, if (e is HttpException) "http_${e.code()}" else e.javaClass.simpleName, nowWallMs()))
            throw e
        }
        log(logLine(rows, "ok", nowWallMs()))
    }

    private suspend fun store(pings: List<OwnedPing>) {
        if (pings.isEmpty()) return
        val rows = pings.map { (ping, owner, readAt) ->
            PendingPingEntity(
                lat = ping.lat,
                lng = ping.lng,
                accuracyM = ping.accuracyM,
                timestamp = Instant.parse(ping.timestamp).toEpochMilli(),
            ).ownedBy(owner, readAt)
        }
        // After a restart of the app Android may give the last position again, while the one before is still stored.
        val known = dao.takenSince(rows.minOf { it.timestamp }).map(::sameFix).toSet()
        val dropped = dao.insertAndMakeRoom(rows.filterNot { sameFix(it) in known }, WaitingData.MAX_PINGS)
        if (dropped > 0) Log.w(TAG, "waiting places full: $dropped dropped")
    }

    private fun sameFix(row: PendingPingEntity): Any = listOf(row.scanScope, row.timestamp, row.lat, row.lng, row.accuracyM)

    private fun PendingPingEntity.toDto() = LocationPingDto(
        lat = lat,
        lng = lng,
        accuracyM = accuracyM,
        timestamp = Instant.ofEpochMilli(timestamp).toString(),
        consentPeriod = consentPeriod,
    )

    companion object {
        private const val TAG = "WaitingPings"

        /** The server refuses a larger request whole, every time. */
        const val MAX_PER_REQUEST: Int = 500

        /** Counts and ages only: no coordinates and no ids. */
        fun logLine(rows: List<PendingPingEntity>, result: String, nowWallMs: Long): String {
            fun ageS(row: PendingPingEntity) = (nowWallMs - row.timestamp) / 1000L
            return "upload: pings=${rows.size} newest_age_s=${ageS(rows.first())} oldest_age_s=${ageS(rows.last())} result=$result"
        }
    }
}
