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
 * - **rejected**: the server answered for the row and will not take it (`ok: false`, or a 4xx other than
 *   429 for the whole request); the queue counts it down towards the drop.
 * - **failed**: no usable answer (network, 5xx, 429, or a reply whose length does not match the
 *   request); the queue keeps it and schedules a retry.
 */
class ScanBatchSender<R>(
    private val toDto: (R) -> SocialScanDto,
    private val post: suspend (List<SocialScanDto>) -> List<SocialScanItemResultDto>,
    private val isPermanentRejection: (Throwable) -> Boolean,
    private val isImmediateDropReason: (String?) -> Boolean = { false },
    private val isImmediateDropException: (Throwable) -> Boolean = { false },
    private val isAuthorizationAborted: (Throwable) -> Boolean = { false },
    private val shouldContinue: suspend () -> Boolean = { true },
) {
    data class Outcome<R>(
        val sent: List<R>,
        val rejected: List<R>,
        val failed: List<R>,
        val sentResults: List<Pair<R, SocialScanItemResultDto>> = emptyList(),
        /** osra-security#113 (#1435): rows refused for good (e.g. `social_monitoring_disabled`); delete at once. */
        val dropped: List<R> = emptyList(),
        /** True when a flush aborted because authorization (consent or pairing scope) changed before or during send. */
        val abortedByScope: Boolean = false,
    )

    suspend fun send(rows: List<R>): Outcome<R> {
        val sent = mutableListOf<R>()
        val sentResults = mutableListOf<Pair<R, SocialScanItemResultDto>>()
        val dropped = mutableListOf<R>()
        val rejected = mutableListOf<R>()
        val failed = mutableListOf<R>()
        var abortedByScope = false
        val chunks = rows.chunked(ScanQueuePolicy.ITEMS_PER_REQUEST)
        for ((index, chunk) in chunks.withIndex()) {
            if (!shouldContinue()) {
                abortedByScope = true
                break
            }
            val answer = try {
                Result.success(post(chunk.map(toDto)))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                Result.failure(e)
            }
            val results = answer.getOrNull()
            when {
                results != null && results.size == chunk.size ->
                    chunk.zip(results).forEach { (row, r) ->
                        if (r.ok) {
                            sent += row
                            sentResults += row to r
                        } else if (isImmediateDropReason(r.reason)) {
                            dropped += row
                        } else {
                            rejected += row
                        }
                    }
                results != null -> {
                    // Mismatched reply size: treat this and remaining chunks as transient failure without extra calls.
                    for (i in index until chunks.size) failed += chunks[i]
                    break
                }
                isAuthorizationAborted(answer.exceptionOrNull()!!) -> {
                    abortedByScope = true
                    break
                }
                isImmediateDropException(answer.exceptionOrNull()!!) -> dropped += chunk
                isPermanentRejection(answer.exceptionOrNull()!!) -> rejected += chunk
                else -> {
                    // Transient transport / 5xx / 429 failure: stop probing this flush and retain remaining chunks.
                    for (i in index until chunks.size) failed += chunks[i]
                    break
                }
            }
        }
        return Outcome(sent, rejected, failed, sentResults, dropped, abortedByScope)
    }
}
