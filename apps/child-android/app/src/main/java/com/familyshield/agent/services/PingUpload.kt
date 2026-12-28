package com.familyshield.agent.services

import com.familyshield.agent.data.db.PendingPingEntity
import com.familyshield.agent.network.dto.LocationPingBatchDto
import com.familyshield.agent.network.dto.LocationPingDto
import java.time.Instant
import kotlinx.coroutines.CancellationException
import retrofit2.HttpException

/**
 * Sends location pings in parts the server accepts (#1867).
 *
 * `POST /v1/location/ping` refuses more than 500 pings with a 400. The phone used to send everything it
 * had kept in one request, so after a long time offline every upload was refused, the fresh position
 * with it, and the pile only grew.
 *
 * The newest ping goes first, so the parent's map is right after the first part. Each part is reported
 * through `onSent` before the next one starts, so a failure in between keeps only what is still unsent.
 */
internal object PingUpload {

    /** The server's limit for one request (`PingBatchEnvelopeSchema` in `services/api/src/routes/location.ts`). */
    const val MAX_PINGS_PER_REQUEST: Int = 500

    /** One ping to send. [storedId] is its Room row, or null while it is only in memory. */
    data class Item(val ping: LocationPingDto, val storedId: Long?)

    fun fromMemory(ping: LocationPingDto) = Item(ping, storedId = null)

    fun fromStore(row: PendingPingEntity) = Item(
        LocationPingDto(
            lat = row.lat,
            lng = row.lng,
            accuracyM = row.accuracyM,
            timestamp = Instant.ofEpochMilli(row.timestamp).toString(),
        ),
        storedId = row.id,
    )

    fun parts(items: List<Item>): List<List<Item>> =
        items.sortedByDescending { Instant.parse(it.ping.timestamp) }.chunked(MAX_PINGS_PER_REQUEST)

    /** The pairing or the consent these positions belong to ended between two parts. */
    class PeriodEnded : Exception()

    /**
     * Throws the first failure; the parts sent before it have already been reported to [onSent]. [mayGoOn] is asked
     * before every request, and a no ends the upload with [PeriodEnded].
     */
    suspend fun send(
        items: List<Item>,
        mayGoOn: () -> Boolean,
        post: suspend (LocationPingBatchDto) -> Unit,
        onSent: suspend (List<Item>) -> Unit,
        nowWallMs: () -> Long = System::currentTimeMillis,
        log: (String) -> Unit,
    ) {
        for (part in parts(items)) {
            if (!mayGoOn()) throw PeriodEnded()
            try {
                post(LocationPingBatchDto(part.map { it.ping }))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                log(logLine(part, result(e), nowWallMs()))
                throw e
            }
            log(logLine(part, "ok", nowWallMs()))
            onSent(part)
        }
    }

    /** Counts and ages only: no coordinates and no ids. */
    fun logLine(part: List<Item>, result: String, nowWallMs: Long): String {
        fun ageS(item: Item) = (nowWallMs - Instant.parse(item.ping.timestamp).toEpochMilli()) / 1000L
        return "upload: pings=${part.size} newest_age_s=${ageS(part.first())} oldest_age_s=${ageS(part.last())} result=$result"
    }

    private fun result(e: Exception): String = if (e is HttpException) "http_${e.code()}" else e.javaClass.simpleName
}
