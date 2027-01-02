package com.familyshield.agent.social

import com.familyshield.agent.network.dto.SocialScanDto
import com.familyshield.agent.network.dto.SocialScanItemResultDto
import kotlinx.coroutines.CancellationException

/**
 * #490: sends a flush as requests of up to [ScanQueuePolicy.ITEMS_PER_REQUEST] captures instead of one
 * request per row, and sorts each row by its own answer. Pure apart from [post], so a JVM row can count
 * the calls.
 *
 * - **sent**: the server answered `ok` for the row; the queue deletes it.
 * - **rejected**: the server answered for the row and will not take it (`ok: false`, or a 4xx for the
 *   whole request that is about its content, see [ScanQueuePolicy.isRefusal]); the queue counts it down towards the drop.
 * - **failed**: no usable answer (network, 5xx, 429, or a reply whose length does not match the
 *   request); the queue keeps it, uncounted, and schedules a retry.
 *
 * #1900: an item refused only because monitoring is paused is **failed** too: it waits.
 *
 * #1900: the first request without a usable answer ends the flush. The rows after it are not tried and are in
 * none of the lists: they simply stay queued.
 *
 * - **unfinished** (#1603): the server is there but could not finish an item of this request. That is about these rows
 *   only, so the flush goes on. After [GIVE_UP_AFTER] such answers in a row it is about the server after all.
 */
class ScanBatchSender<R>(
    private val toDto: (R) -> SocialScanDto,
    private val post: suspend (List<SocialScanDto>, planVersion: Int?) -> List<SocialScanItemResultDto>,
    private val isPermanentRejection: (Throwable) -> Boolean,
    private val isImmediateDropReason: (String?) -> Boolean = { false },
    /** Whether an item's reason only means that monitoring is paused. */
    private val isPauseReason: (String?) -> Boolean = { false },
    private val isImmediateDropException: (Throwable) -> Boolean = { false },
    /** Whether the server was reached and could not answer (5xx), as opposed to not being reached. */
    private val isServerFault: (Throwable) -> Boolean = { false },
    /** The time the server asked to wait, from a failed request. */
    private val retryAfterMs: (Throwable) -> Long? = { null },
    /** Whether a failed request says that an item in it could not be finished, see [ScanQueuePolicy.isUnfinished]. */
    private val isUnfinished: (Throwable) -> Boolean = { false },
    /** Asked before each request: false ends the flush (consent withdrawn or pairing changed meanwhile). */
    private val mayContinue: () -> Boolean = { true },
    /** Asked for each row right before its request: false leaves the row out, and it is in none of the lists. */
    private val mayGo: (R) -> Boolean = { true },
    /** ADR-0099: rows with different plan numbers never share a request. */
    private val planVersion: (R) -> Int? = { null },
) {
    data class Outcome<R>(
        val sent: List<R>,
        val rejected: List<R>,
        val failed: List<R>,
        val sentResults: List<Pair<R, SocialScanItemResultDto>> = emptyList(),
        /** osra-security#113 (#1435): rows refused for good (e.g. `social_monitoring_disabled`); delete at once. */
        val dropped: List<R> = emptyList(),
        /** #1900: [failed] because of the server (5xx or a reply that does not line up), not the connection. */
        val serverFault: Boolean = false,
        /** #1603: those of [rejected] whose ID the server knows from another line; they need a new one. */
        val idTaken: List<R> = emptyList(),
        /** The server named this time for the next try. */
        val retryAfterMs: Long? = null,
        val unfinished: List<R> = emptyList(),
        /** The longest time the server named for [unfinished]. */
        val unfinishedAfterMs: Long? = null,
        /** Too many requests in a row were [unfinished], so the rest was not tried. */
        val gaveUp: Boolean = false,
    )

    /** [alone] marks rows that go out one per request (#1900: rows set aside after repeated server faults). */
    suspend fun send(rows: List<R>, alone: (R) -> Boolean = { false }): Outcome<R> {
        val sent = mutableListOf<R>()
        val sentResults = mutableListOf<Pair<R, SocialScanItemResultDto>>()
        val dropped = mutableListOf<R>()
        val rejected = mutableListOf<R>()
        val failed = mutableListOf<R>()
        val idTaken = mutableListOf<R>()
        var serverFault = false
        var askedToWaitMs: Long? = null
        val unfinished = mutableListOf<R>()
        var unfinishedAfterMs: Long? = null
        var unfinishedInARow = 0
        val (single, grouped) = rows.partition(alone)
        // Chunked first: a new message goes with or right after the first request, also when its number is another one.
        val requests = grouped.chunked(ScanQueuePolicy.ITEMS_PER_REQUEST).flatMap { it.groupBy(planVersion).values }
        for (planned in requests + single.map(::listOf)) {
            if (failed.isNotEmpty() || unfinishedInARow >= GIVE_UP_AFTER || !mayContinue()) break
            val chunk = planned.filter(mayGo)
            if (chunk.isEmpty()) continue
            val answer = try {
                Result.success(post(chunk.map(toDto), planVersion(chunk.first())))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                Result.failure(e)
            }
            val error = answer.exceptionOrNull()
            if (error != null && isUnfinished(error)) {
                unfinished += chunk
                unfinishedAfterMs = listOfNotNull(unfinishedAfterMs, retryAfterMs(error)).maxOrNull()
                unfinishedInARow += 1
                continue
            }
            unfinishedInARow = 0
            val results = answer.getOrNull()
            when {
                results != null && results.size == chunk.size ->
                    chunk.zip(results).forEach { (row, r) ->
                        if (r.ok) {
                            sent += row
                            sentResults += row to r
                        } else if (isImmediateDropReason(r.reason)) {
                            dropped += row
                        } else if (isPauseReason(r.reason)) {
                            failed += row
                        } else {
                            rejected += row
                            if (r.reason == ScanQueuePolicy.EVENT_ID_REUSED) idTaken += row
                        }
                    }
                results != null -> { // a reply that does not line up with the request
                    failed += chunk
                    serverFault = true
                }
                isImmediateDropException(error!!) -> dropped += chunk
                isPermanentRejection(error) -> rejected += chunk
                else -> {
                    failed += chunk
                    serverFault = isServerFault(error)
                    askedToWaitMs = retryAfterMs(error)
                }
            }
        }
        return Outcome(
            sent, rejected, failed, sentResults, dropped, serverFault, idTaken, askedToWaitMs,
            unfinished, unfinishedAfterMs, gaveUp = unfinishedInARow >= GIVE_UP_AFTER,
        )
    }

    companion object {
        const val GIVE_UP_AFTER = 3
    }
}
